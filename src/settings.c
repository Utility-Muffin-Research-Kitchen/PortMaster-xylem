#define _GNU_SOURCE
#include <strings.h>
#define CAT_IMPLEMENTATION
#include "catastrophe.h"
#define CAT_WIDGETS_IMPLEMENTATION
#include "catastrophe_widgets.h"
#include "cJSON.h"

#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

/* PortMaster Settings: Leaf's settings screens (Catastrophe's widgets) over
 * scripts/maintenance.py, which does the work in a child process. */

enum { LAYOUT, CARD, MOVE, UPDATE, RESET, SYNC, REPAIR, MENU_COUNT };

/* Leaf stops an app with SIGTERM. SDL still turns it into a quit (B), and a
 * running action is told too, so a Move rolls back instead of being cut off. */
static volatile sig_atomic_t stop_requested;
static struct sigaction sdl_term, sdl_hup;

static void on_stop(int sig)
{
    stop_requested = 1;
    const struct sigaction *sdl = sig == SIGTERM ? &sdl_term : &sdl_hup;
    if (sdl->sa_flags & SA_SIGINFO) {
        if (sdl->sa_sigaction) sdl->sa_sigaction(sig, NULL, NULL);
    } else if (sdl->sa_handler != SIG_DFL && sdl->sa_handler != SIG_IGN && sdl->sa_handler) {
        sdl->sa_handler(sig);
    }
}

static bool stopping(void)
{
    return stop_requested != 0;
}

static const cJSON *field(const cJSON *object, const char *name)
{
    return cJSON_GetObjectItemCaseSensitive(object, name);
}

static const char *text(const cJSON *object, const char *name)
{
    const char *s = cJSON_GetStringValue(field(object, name));
    return s ? s : "";
}

static void worker_args(char *args[], char *script, const char *action,
                       const char *a, const char *b)
{
    args[0] = "python3";
    args[1] = script;
    args[2] = (char *)action;
    int n = 3;
    if (a) args[n++] = (char *)a;
    if (b) args[n++] = (char *)b;
    args[n] = NULL;
}

static bool open_pipe(int pipefd[2])
{
#ifdef __linux__
    return pipe2(pipefd, O_CLOEXEC) == 0;
#else
    if (pipe(pipefd) < 0) return false;
    if (fcntl(pipefd[0], F_SETFD, FD_CLOEXEC) < 0 || fcntl(pipefd[1], F_SETFD, FD_CLOEXEC) < 0) {
        close(pipefd[0]);
        close(pipefd[1]);
        return false;
    }
    return true;
#endif
}

/* One maintenance.py action. Read-only ones (status, ports) may be cancelled
 * with B; an action that changes files is only ever told to stop by SIGTERM. */
typedef struct {
    char *script;
    const char *action, *a, *b;
    bool read_only;
    int cancel;          /* set by the process screen's B */
    char output[4096];
    size_t len;
    int status;          /* exit status, or -1 when it couldn't run */
} run;

static int run_worker(void *userdata)
{
    run *r = userdata;
    r->len = 0;
    r->output[0] = '\0';
    r->status = -1;
    int pipefd[2];
    if (!open_pipe(pipefd)) return -1;
    char *args[6];
    worker_args(args, r->script, r->action, r->a, r->b);
    posix_spawn_file_actions_t actions;
    pid_t pid = 0;
    int err = posix_spawn_file_actions_init(&actions);
    if (!err) {
        /* dup2 clears close-on-exec on the worker's stdout and stderr only. */
        err = posix_spawn_file_actions_adddup2(&actions, pipefd[1], STDOUT_FILENO);
        if (!err) err = posix_spawn_file_actions_adddup2(&actions, pipefd[1], STDERR_FILENO);
        if (!err) err = posix_spawnp(&pid, args[0], &actions, NULL, args, environ);
        posix_spawn_file_actions_destroy(&actions);
    }
    close(pipefd[1]);
    if (err) {
        close(pipefd[0]);
        return -1;
    }
    bool told = false;
    for (;;) {
        if (!told && ((r->read_only && r->cancel) || stop_requested)) {
            kill(pid, SIGTERM);
            told = true;
        }
        struct pollfd pfd = {.fd = pipefd[0], .events = POLLIN};
        int ready = poll(&pfd, 1, 100);
        if (ready < 0 && errno != EINTR) break;
        if (ready <= 0) continue;
        char buf[1024];
        ssize_t got = read(pipefd[0], buf, sizeof(buf));
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) break;
        size_t room = sizeof(r->output) - 1 - r->len;
        size_t take = (size_t)got < room ? (size_t)got : room;
        memcpy(r->output + r->len, buf, take);
        r->len += take;
        r->output[r->len] = '\0';
    }
    close(pipefd[0]);
    int status = 0;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) return -1;
    }
    r->status = WIFEXITED(status) ? WEXITSTATUS(status) : 1;
    return r->status == 0 ? 0 : -1;
}

static void trim(char *s)
{
    size_t n = strlen(s);
    while (n && (s[n - 1] == '\n' || s[n - 1] == '\r' || s[n - 1] == ' ')) s[--n] = '\0';
}

/* ── Screens ──────────────────────────────────────────────────────────── */

static cat_status_bar_opts status_bar;
static bool have_status_bar;

static cat_status_bar_opts *bar(void)
{
    return have_status_bar ? &status_bar : NULL;
}

static void show_message(const char *message)
{
    if (stop_requested || !message || !*message) return;
    cat_footer_item footer[] = {
        {.button = CAT_BTN_A, .label = "OK", .is_confirm = true},
    };
    cat_message_opts opts = {
        .message = message,
        .footer = footer,
        .footer_count = 1,
        .cancel_requested = stopping,
    };
    cat_confirm_result result = {0};
    (void)cat_confirmation(&opts, &result);
}

static bool confirm(const char *message, const char *yes)
{
    if (stop_requested) return false;
    cat_footer_item footer[] = {
        {.button = CAT_BTN_B, .label = "Cancel"},
        {.button = CAT_BTN_A, .label = yes, .is_confirm = true},
    };
    cat_message_opts opts = {
        .message = message,
        .footer = footer,
        .footer_count = 2,
        .cancel_requested = stopping,
    };
    cat_confirm_result result = {0};
    return cat_confirmation(&opts, &result) == CAT_OK && result.confirmed && !stop_requested;
}

/* Run an action behind Leaf's progress screen. Returns the worker's status;
 * r->output holds what it printed. */
static int process(run *r, const char *message, const char *detail)
{
    char *dynamic = (char *)detail;
    cat_process_opts opts = {
        .message = message,
        .interrupt_signal = &r->cancel,
        .interrupt_button = r->read_only ? CAT_BTN_B : CAT_BTN_NONE,
        .dynamic_message = detail ? &dynamic : NULL,
        .message_lines = 2,
    };
    r->cancel = 0;
    (void)cat_process_message(&opts, run_worker, r);
    trim(r->output);
    return r->status;
}

static cJSON *read_json(run *r)
{
    if (r->status != 0) return NULL;
    cJSON *doc = cJSON_Parse(r->output);
    if (cJSON_IsObject(doc)) return doc;
    cJSON_Delete(doc);
    return NULL;
}

static void show_result(run *r, const char *fallback_ok, const char *fallback_fail)
{
    if (stop_requested) return;
    show_message(r->len ? r->output : r->status == 0 ? fallback_ok : fallback_fail);
}

static void move_ports(char *script)
{
    int index = 0, top = 0;
    while (!stop_requested) {
        run r = {.script = script, .action = "ports", .read_only = true};
        process(&r, "Reading your ports", "Press B to go back.");
        if (stop_requested || r.cancel) return;
        cJSON *listing = read_json(&r);
        if (!listing) {
            show_message(r.len ? r.output : "Couldn't read your ports.");
            return;
        }
        show_message(text(listing, "notice"));
        const cJSON *ports = field(listing, "ports");
        int count = cJSON_GetArraySize(ports);
        if (!cJSON_IsTrue(field(listing, "second"))) {
            cJSON_Delete(listing);
            show_message("Insert your second card to move a port between your cards.");
            return;
        }
        if (count == 0) {
            cJSON_Delete(listing);
            show_message("You don't have any port launchers on your mounted cards.");
            return;
        }
        cat_list_item *items = calloc((size_t)count, sizeof(*items));
        char (*detail)[64] = calloc((size_t)count, sizeof(*detail));
        char (*label)[256] = calloc((size_t)count, sizeof(*label));
        if (!items || !detail || !label) {
            free(items);
            free(detail);
            free(label);
            cJSON_Delete(listing);
            return;
        }
        for (int i = 0; i < count; i++) {
            const cJSON *port = cJSON_GetArrayItem(ports, i);
            const cJSON *size = field(port, "size");
            const char *where = strcmp(text(port, "source"), "primary") == 0 ? "LEAF" : "SD2";
            if (cJSON_IsNumber(size))
                snprintf(detail[i], sizeof(detail[i]), "%s  %.1f MiB", where, size->valuedouble / 1048576);
            else
                snprintf(detail[i], sizeof(detail[i]), "%s", where);
            /* The launcher's name as the library shows it, without ".sh". */
            snprintf(label[i], sizeof(label[i]), "%s", text(port, "name"));
            size_t n = strlen(label[i]);
            if (n > 3 && strcasecmp(label[i] + n - 3, ".sh") == 0) label[i][n - 3] = '\0';
            items[i] = (cat_list_item){.label = label[i], .trailing_text = detail[i]};
        }
        cat_footer_item footer[] = {
            {.button = CAT_BTN_B, .label = "Back"},
            {.button = CAT_BTN_A, .label = "Move", .is_confirm = true},
        };
        cat_list_opts opts = cat_list_default_opts("Move Ports Between Cards", items, count);
        opts.footer = footer;
        opts.footer_count = 2;
        opts.status_bar = bar();
        opts.initial_index = index < count ? index : count - 1;
        opts.visible_start_index = top;
        opts.cancel_requested = stopping;
        opts.item_font = cat_get_font(CAT_FONT_MEDIUM);
        cat_list_result result = {0};
        int rc = cat_list(&opts, &result);
        free(items);
        free(detail);
        free(label);
        if (rc != CAT_OK || result.selected_index < 0 || stop_requested) {
            cJSON_Delete(listing);
            return;
        }
        index = result.selected_index;
        top = result.visible_start_index;
        const cJSON *port = cJSON_GetArrayItem(ports, index);
        char name[512], source[32], prompt[1024];
        snprintf(name, sizeof(name), "%s", text(port, "name"));
        snprintf(source, sizeof(source), "%s", text(port, "source"));
        cJSON_Delete(listing);
        snprintf(prompt, sizeof(prompt),
                 "Move %.*s from your %s to your %s?\n\nKeep both cards inserted until the move completes.",
                 (int)(strlen(name) > 3 && strcasecmp(name + strlen(name) - 3, ".sh") == 0
                       ? strlen(name) - 3 : strlen(name)), name, strcmp(source, "primary") == 0 ? "primary card" : "second card",
                 strcmp(source, "primary") == 0 ? "second card" : "primary card");
        if (!confirm(prompt, "Move")) {
            if (stop_requested) return;
            continue;
        }
        run m = {.script = script, .action = "move", .a = source, .b = name};
        process(&m, "Moving your port", "Keep both cards inserted.");
        show_result(&m, "Port moved.", "Couldn't move that port.");
    }
}

static void action(char *script, const char *name, const char *message, const char *detail,
                   const char *question, const char *yes)
{
    if (question && !confirm(question, yes)) return;
    run r = {.script = script, .action = name};
    process(&r, message, detail);
    show_result(&r, "Done.", "Couldn't complete that action.");
}

static int gui(const char *pak, char *script)
{
    char font[PATH_MAX];
    if (snprintf(font, sizeof(font), "%s/res/font.ttf", pak) >= (int)sizeof(font)) return 1;
    /* Leaf's own font when the launcher names one, else Catastrophe's copy. */
    const char *leaf_font = getenv("CAT_FONT_PATH");
    cat_config cfg = {.window_title = "PortMaster Settings",
                      .font_path = leaf_font && access(leaf_font, R_OK) == 0 ? leaf_font
                                   : access(font, R_OK) == 0 ? font : NULL};
    if (cat_init(&cfg) != 0) return 1;
    struct sigaction stop = {.sa_handler = on_stop};
    sigemptyset(&stop.sa_mask);
    sigaction(SIGTERM, &stop, &sdl_term);
    sigaction(SIGHUP, &stop, &sdl_hup);
    cat_activate_window();
    have_status_bar = cat_status_bar_from_env(&status_bar);

    cat_option layouts[] = {
        {.label = "Nintendo", .value = "nintendo"},
        {.label = "Xbox", .value = "x360"},
    };
    cat_option sources[] = {
        {.label = "Primary Card", .value = "primary"},
        {.label = "Second Card", .value = "secondary_sd"},
    };
    cat_option none[] = {{.label = "", .value = ""}};
    cat_options_item items[MENU_COUNT] = {
        [LAYOUT] = {.label = "Button Layout", .type = CAT_OPT_STANDARD, .options = layouts, .option_count = 2},
        [CARD] = {.label = "Default Install Card", .type = CAT_OPT_STANDARD, .options = sources, .option_count = 2},
        [MOVE] = {.label = "Move Ports Between Cards", .type = CAT_OPT_CLICKABLE, .options = none, .option_count = 1},
        [UPDATE] = {.label = "Update PortMaster GUI", .type = CAT_OPT_CLICKABLE, .options = none, .option_count = 1},
        [RESET] = {.label = "Reset PortMaster to Bundled", .type = CAT_OPT_CLICKABLE, .options = none, .option_count = 1},
        [SYNC] = {.label = "Sync Artwork & Rescan Library", .type = CAT_OPT_CLICKABLE, .options = none, .option_count = 1},
        [REPAIR] = {.label = "Repair Manual Port Drops", .type = CAT_OPT_CLICKABLE, .options = none, .option_count = 1},
    };
    cat_footer_item footer[] = {
        {.button = CAT_BTN_B, .label = "Back"},
        {.button = CAT_BTN_A, .label = "Select", .is_confirm = true},
    };

    run status = {.script = script, .action = "status", .read_only = true};
    process(&status, "Reading your cards", NULL);
    int focused = 0, top = 0;
    char second_label[64];
    while (!stop_requested && !status.cancel) {
        cJSON *catalog = read_json(&status);
        if (!catalog) {
            show_message(status.len ? status.output : "Couldn't open your PortMaster settings.");
            break;
        }
        show_message(text(catalog, "notice"));
        bool second = cJSON_IsTrue(field(catalog, "second"));
        items[LAYOUT].selected_option = strcmp(text(catalog, "layout"), "x360") == 0;
        items[CARD].selected_option = strcmp(text(catalog, "source"), "secondary_sd") == 0;
        snprintf(second_label, sizeof(second_label), "%s", second ? "Second Card" : "Second Card (Not Inserted)");
        sources[1].label = second_label;
        cJSON_Delete(catalog);

        cat_options_list_opts opts = {
            .title = "PortMaster Settings",
            .items = items,
            .item_count = MENU_COUNT,
            .footer = footer,
            .footer_count = 2,
            .status_bar = bar(),
            .initial_selected_index = focused,
            .visible_start_index = top,
            .return_on_option_change = true,
        };
        cat_options_list_result result = {0};
        int rc = cat_options_list(&opts, &result);
        if (rc != CAT_OK || result.action == CAT_ACTION_BACK || stop_requested) break;
        focused = result.focused_index;
        top = result.visible_start_index;
        if (result.action == CAT_ACTION_OPTION_CHANGED && (focused == LAYOUT || focused == CARD)) {
            run r = {.script = script, .action = "preference",
                     .a = focused == LAYOUT ? "controller_layout" : "install_source",
                     .b = items[focused].options[items[focused].selected_option].value};
            run_worker(&r);
            trim(r.output);
            if (r.status != 0) show_message(r.len ? r.output : "Couldn't save that setting.");
        } else if (result.action == CAT_ACTION_SELECTED) {
            switch (focused) {
            case MOVE:
                move_ports(script);
                break;
            case UPDATE:
                action(script, "update", "Updating PortMaster",
                       "Downloading and checking the latest PortMaster GUI.",
                       "Download the latest PortMaster GUI?\n\nYour configuration, downloaded runtimes, themes, and queued installs stay.",
                       "Update");
                break;
            case RESET:
                action(script, "reset", "Restoring PortMaster", NULL,
                       "Restore the PortMaster GUI bundled with this pak?\n\nYour configuration, downloaded runtimes, themes, and queued installs stay.",
                       "Restore");
                break;
            case SYNC:
                action(script, "sync", "Syncing your ports", "Adding cover art and rescanning your library.", NULL, NULL);
                break;
            case REPAIR:
                action(script, "repair", "Repairing your ports", "Checking every port folder. This can take a while.", NULL, NULL);
                break;
            }
        }
        if (stop_requested) break;
        status = (run){.script = script, .action = "status", .read_only = true};
        run_worker(&status);
        trim(status.output);
    }
    cat_quit();
    return 0;
}

int main(int argc, char **argv)
{
    if (argc == 4 && strcmp(argv[1], "--cover") == 0) {
        SDL_Surface *image = IMG_Load(argv[2]);
        if (!image) return 1;
        int result = IMG_SavePNG(image, argv[3]);
        SDL_FreeSurface(image);
        return result != 0;
    }
    const char *pak = getenv("LEAF_PM_PAK_DIR");
    if (!pak || !*pak) {
        fputs("Open PortMaster Settings through settings.sh.\n", stderr);
        return 1;
    }
    char script[PATH_MAX];
    if (snprintf(script, sizeof(script), "%s/scripts/maintenance.py", pak) >= (int)sizeof(script))
        return 1;
    if (argc >= 3 && argc <= 5 && strcmp(argv[1], "--cli") == 0) {
        char *args[6];
        worker_args(args, script, argv[2], argc >= 4 ? argv[3] : NULL, argc >= 5 ? argv[4] : NULL);
        execvp(args[0], args);
        perror(args[0]);
        return 1;
    }
    if (argc != 1) return 2;
    return gui(pak, script);
}
