#define _GNU_SOURCE
#include <assert.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv)
{
    Dl_info info;
    assert(argc == 2);
    assert(dladdr(dlsym(RTLD_DEFAULT, "open"), &info));
    assert(strstr(info.dli_fname, argv[1]));
    assert(open("/sys/class/pwm/leaf-pm-test", O_WRONLY) == -1 && errno == EACCES);
    assert(openat(AT_FDCWD, "/sys/class/pwm/leaf-pm-test", O_RDONLY | O_CREAT, 0600)
           == -1 && errno == EACCES);
    assert(fopen("/sys/class/pwmchip999/leaf-pm-test", "w") == NULL && errno == EACCES);
    FILE *file = fopen("tests/preload.c", "r");
    assert(file && fclose(file) == 0);
    puts(info.dli_fname);
    return 0;
}
