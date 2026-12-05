#define _GNU_SOURCE
#include <strings.h>
#define CAT_IMPLEMENTATION
#include "catastrophe.h"
#include "cJSON.h"

#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

enum { LAYOUT, CARD, MOVE, UPDATE, RESET, SYNC, REPAIR, MENU_COUNT };
static const char *const menu[] = {
    "Button Layout", "Default Install Card", "Move Ports Between Cards",
    "Update PortMaster GUI", "Reset PortMaster to Bundled",
    "Sync Artwork & Rescan Library", "Repair Manual Port Drops"
};

enum job_kind { JOB_STATUS, JOB_PORTS, JOB_ACTION };

struct job {
    pid_t pid;
    int fd;
    char *output;
    size_t len, cap;
    enum job_kind kind;
    bool stopping;
};

/* Leaf stops an app with SIGTERM. A running action gets it too, so a Move
 * rolls back instead of being cut off. */
static volatile sig_atomic_t stop_requested;

static void on_stop(int sig)
{
    (void)sig;
    stop_requested = 1;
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

static bool start(struct job *job, char *script, const char *action, const char *a, const char *b)
{
    int pipefd[2];
    if (!open_pipe(pipefd)) return false;
    if (fcntl(pipefd[0], F_SETFL, O_NONBLOCK) < 0) {
        close(pipefd[0]);
        close(pipefd[1]);
        return false;
    }
    char *args[6];
    worker_args(args, script, action, a, b);
    posix_spawn_file_actions_t actions;
    int err = posix_spawn_file_actions_init(&actions);
    if (!err) {
        /* dup2 clears close-on-exec on the worker's stdout and stderr only. */
        err = posix_spawn_file_actions_adddup2(&actions, pipefd[1], STDOUT_FILENO);
        if (!err) err = posix_spawn_file_actions_adddup2(&actions, pipefd[1], STDERR_FILENO);
        if (!err) err = posix_spawnp(&job->pid, args[0], &actions, NULL, args, environ);
        posix_spawn_file_actions_destroy(&actions);
    }
    close(pipefd[1]);
    if (err) {
        close(pipefd[0]);
        job->pid = 0;
        return false;
    }
    job->fd = pipefd[0];
    cat_set_idle_wake_fd(job->fd);
    job->kind = strcmp(action, "status") == 0 ? JOB_STATUS
              : strcmp(action, "ports") == 0 ? JOB_PORTS : JOB_ACTION;
    job->stopping = false;
    job->len = 0;
    if (job->output) job->output[0] = '\0';
    return true;
}

/* Stop a read-only job (status or ports) at once; it changes nothing. */
static void cancel(struct job *job)
{
    if (!job->pid) return;
    kill(job->pid, SIGTERM);
    while (waitpid(job->pid, NULL, 0) < 0 && errno == EINTR) {}
    cat_set_idle_wake_fd(-1);
    close(job->fd);
    job->pid = 0;
}

static void output_read(struct job *job)
{
    char buf[4096];
    ssize_t received;
    while ((received = read(job->fd, buf, sizeof(buf))) > 0) {
        size_t total = job->len + (size_t)received + 1;
        if (total > 8 * 1024 * 1024) continue;
        if (total > job->cap) {
            size_t cap = total * 2;
            char *out = realloc(job->output, cap);
            if (!out) continue;
            job->cap = cap;
            job->output = out;
        }
        memcpy(job->output + job->len, buf, (size_t)received);
        job->len += (size_t)received;
        job->output[job->len] = '\0';
    }
}

static bool finish(struct job *job, int *result)
{
    if (!job->pid) return false;
    output_read(job);
    int status = 0;
    pid_t waited = waitpid(job->pid, &status, WNOHANG);
    if (waited == 0 || (waited < 0 && errno == EINTR)) return false;
    output_read(job);
    cat_set_idle_wake_fd(-1);
    close(job->fd);
    job->pid = 0;
    *result = waited > 0 && WIFEXITED(status) ? WEXITSTATUS(status) : 1;
    return true;
}

static void draw(cJSON *catalog, cJSON *listing, bool moving, int selected, const char *message,
                 bool busy, bool cancellable)
{
    cat_theme *theme = cat_get_theme();
    TTF_Font *title = cat_get_font(CAT_FONT_EXTRA_LARGE);
    TTF_Font *body = cat_get_font(CAT_FONT_MEDIUM);
    TTF_Font *small = cat_get_font(CAT_FONT_SMALL);
    int w = cat_get_screen_width(), h = cat_get_screen_height();
    int margin = w / 18, top = h * 16 / 100, row_h = h * 9 / 100;
    int width = w - 2 * margin, baseline = top + 7 * row_h;
    const cJSON *ports = field(listing, "ports");
    int count = moving ? cJSON_GetArraySize(ports) : MENU_COUNT;
    int first = selected / 7 * 7;
    bool second = cJSON_IsTrue(field(catalog, "second"));

    cat_clear_screen();
    cat_draw_text(title, moving ? "Move Ports Between Cards" : "PortMaster Settings",
                  margin, h / 20, theme->text);
    for (int i = first; i < count && i < first + 7; i++) {
        int y = top + (i - first) * row_h;
        int centered = y + (row_h - TTF_FontHeight(body)) / 2;
        cat_draw_color fg = i == selected ? theme->highlighted_text : theme->text;
        if (i == selected)
            cat_draw_rect(margin - 10, y + 2, width + 20, row_h - 4, theme->highlight);
        char detail[96] = "";
        const char *label;
        if (moving) {
            const cJSON *port = cJSON_GetArrayItem(ports, i);
            const char *badge = strcmp(text(port, "source"), "primary") == 0 ? "LEAF" : "SD2";
            const cJSON *size = field(port, "size");
            label = text(port, "name");
            if (cJSON_IsNumber(size))
                snprintf(detail, sizeof(detail), "[%s]  %.1f MiB", badge, size->valuedouble / 1048576);
            else
                snprintf(detail, sizeof(detail), "[%s]  Size unavailable", badge);
        } else {
            label = menu[i];
            if (i == LAYOUT)
                snprintf(detail, sizeof(detail), "%s", strcmp(text(catalog, "layout"), "x360") == 0
                         ? "Xbox (A = South, B = East)" : "Nintendo (A = East, B = South)");
            if (i == CARD)
                snprintf(detail, sizeof(detail), "%s", strcmp(text(catalog, "source"), "secondary_sd") == 0
                         ? (second ? "Second Card" : "Second Card (not inserted)")
                         : (second ? "Primary Card (LEAF)" : "Primary Card (LEAF)  |  SD2 not inserted"));
        }
        int detail_w = 0;
        TTF_SizeUTF8(small, detail, &detail_w, NULL);
        cat_draw_text_ellipsized(body, label, margin, centered, fg, width - detail_w - 12);
        if (detail[0])
            cat_draw_text(small, detail, w - margin - detail_w,
                          y + (row_h - TTF_FontHeight(small)) / 2, fg);
    }
    if (moving && !count)
        cat_draw_text(body, listing ? "You don't have any port launchers on your mounted cards."
                                    : "Reading your ports...", margin, top, theme->text);
    cat_draw_text_wrapped(small, message, margin, baseline + h / 65, width,
                          theme->emphasis, CAT_ALIGN_LEFT);
    const char *hint = busy ? (cancellable ? (moving ? "Please wait     B  Back" : "Please wait     B  Exit")
                                           : "Please wait")
                     : moving ? "A  Move     B  Back" : "A  Select     B  Exit";
    cat_draw_text(small, hint, margin, h - h / 16, theme->hint);
    cat_present();
}

static void show_notice(cJSON *doc, char *message, size_t size)
{
    const char *notice = text(doc, "notice");
    if (*notice) snprintf(message, size, "%s", notice);
}

static int gui(const char *pak, char *script)
{
    char font[PATH_MAX];
    if (snprintf(font, sizeof(font), "%s/res/font.ttf", pak) >= (int)sizeof(font)) return 1;
    cat_config cfg = {.window_title = "PortMaster Settings", .disable_background = true,
                      .font_path = access(font, R_OK) == 0 ? font : NULL};
    if (cat_init(&cfg) != 0) return 1;
    struct sigaction stop = {.sa_handler = on_stop};
    sigemptyset(&stop.sa_mask);
    sigaction(SIGTERM, &stop, NULL);
    sigaction(SIGHUP, &stop, NULL);
    cat_activate_window();
    cJSON *catalog = NULL, *listing = NULL;
    struct job job = {0};
    char message[768] = "Reading your cards...";
    bool moving = false, running = true;
    int selected = 0;
    if (!start(&job, script, "status", NULL, NULL)) {
        snprintf(message, sizeof(message), "Couldn't open your PortMaster settings.");
    }
    while (running) {
        if (stop_requested) {
            if (!job.pid) {
                running = false;
            } else if (job.kind != JOB_ACTION) {
                cancel(&job);
                running = false;
            } else if (!job.stopping) {
                /* The worker rolls back and exits; quit once it has. */
                kill(job.pid, SIGTERM);
                job.stopping = true;
                snprintf(message, sizeof(message), "Stopping safely...");
            }
        }
        int result;
        if (finish(&job, &result)) {
            if (job.stopping) {
                running = false;
            } else if (job.kind != JOB_ACTION && result == 0) {
                cJSON *next = cJSON_Parse(job.output ? job.output : "");
                if (cJSON_IsObject(next)) {
                    if (strcmp(message, "Reading your cards...") == 0) message[0] = '\0';
                    show_notice(next, message, sizeof(message));
                    if (job.kind == JOB_STATUS) {
                        cJSON_Delete(catalog);
                        catalog = next;
                    } else {
                        cJSON_Delete(listing);
                        listing = next;
                        cJSON *second = cJSON_GetObjectItemCaseSensitive(catalog, "second");
                        if (cJSON_IsBool(second))
                            second->type = cJSON_IsTrue(field(listing, "second")) ? cJSON_True : cJSON_False;
                        int count = cJSON_GetArraySize(field(listing, "ports"));
                        if (selected >= count) selected = count > 0 ? count - 1 : 0;
                    }
                } else {
                    cJSON_Delete(next);
                    snprintf(message, sizeof(message), "Couldn't read your card list.");
                }
            } else if (job.kind != JOB_ACTION) {
                snprintf(message, sizeof(message), "Couldn't read your card list.");
            } else {
                snprintf(message, sizeof(message), "%s", job.len ? job.output :
                         result ? "Couldn't complete that action." : "Your preference was saved.");
                message[strcspn(message, "\r\n")] = '\0';
                if (result == 0 && !start(&job, script, moving ? "ports" : "status", NULL, NULL))
                    snprintf(message, sizeof(message), "Couldn't refresh your card list.");
            }
        }
        cat_input_event event;
        while (running && cat_poll_input(&event)) {
            if (!event.pressed) continue;
            bool back = event.button == CAT_BTN_B || event.button == CAT_BTN_QUIT;
            if (job.pid) {
                /* B leaves a screen that is still reading, never an action:
                 * a Move, an update or a repair runs to the end. */
                if (!back || job.kind == JOB_ACTION) continue;
                cancel(&job);
                if (job.kind == JOB_STATUS && !catalog) message[0] = '\0';
            }
            if (back) {
                if (moving && event.button == CAT_BTN_B) {
                    moving = false;
                    selected = MOVE;
                    message[0] = '\0';
                } else running = false;
                continue;
            }
            const cJSON *ports = field(listing, "ports");
            int count = moving ? cJSON_GetArraySize(ports) : MENU_COUNT;
            if (count && event.button == CAT_BTN_UP) selected = (selected + count - 1) % count;
            if (count && event.button == CAT_BTN_DOWN) selected = (selected + 1) % count;
            bool side = !moving && selected <= CARD &&
                        (event.button == CAT_BTN_LEFT || event.button == CAT_BTN_RIGHT);
            if (event.repeated || (event.button != CAT_BTN_A && !side)) continue;
            const char *action = NULL, *a = NULL, *b = NULL, *progress = "Working on your request...";
            bool second = cJSON_IsTrue(field(catalog, "second"));
            if (moving) {
                if (!count) continue;
                if (!second) {
                    snprintf(message, sizeof(message), "Insert your second card to move this port.");
                    continue;
                }
                const cJSON *port = cJSON_GetArrayItem(ports, selected);
                action = "move"; a = text(port, "source"); b = text(port, "name");
                progress = "Moving your port. Keep both cards inserted.";
            } else if (!catalog && selected <= CARD) {
                continue;
            } else if (selected == LAYOUT) {
                action = "preference"; a = "controller_layout";
                b = strcmp(text(catalog, "layout"), "x360") == 0 ? "nintendo" : "x360";
            } else if (selected == CARD) {
                action = "preference"; a = "install_source";
                b = strcmp(text(catalog, "source"), "secondary_sd") == 0 ? "primary" : "secondary_sd";
            } else if (selected == MOVE) {
                moving = true;
                selected = 0;
                cJSON_Delete(listing);
                listing = NULL;
                snprintf(message, sizeof(message), "%s", second ? "" : "Your second card isn't inserted.");
                if (!start(&job, script, "ports", NULL, NULL))
                    snprintf(message, sizeof(message), "Couldn't read your ports.");
            } else if (selected == UPDATE) {
                action = "update";
                progress = "Downloading and checking the latest PortMaster GUI...";
            } else if (selected == RESET) {
                action = "reset";
                progress = "Restoring the bundled PortMaster GUI...";
            } else if (selected == SYNC || selected == REPAIR) {
                action = selected == SYNC ? "sync" : "repair";
                progress = "Checking your ports and syncing the library...";
            }
            if (action)
                snprintf(message, sizeof(message), "%s", start(&job, script, action, a, b)
                         ? progress : "Couldn't start that action.");
        }
        draw(catalog, listing, moving, selected, message, job.pid != 0,
             job.pid != 0 && job.kind != JOB_ACTION);
        SDL_Delay(16);
    }
    if (job.pid) cancel(&job);
    cJSON_Delete(catalog);
    cJSON_Delete(listing);
    free(job.output);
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
