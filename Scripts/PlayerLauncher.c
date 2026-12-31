// Preserve the SDK launcher's arguments, environment and PID, but enter the real
// .app executable path so Launch Services sees the per-device bundle identity.
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    char self[PATH_MAX], target[PATH_MAX], resolved[PATH_MAX];
    uint32_t length = sizeof(self);
    if (argc < 1 || _NSGetExecutablePath(self, &length) != 0) return 125;
    char *slash = strrchr(self, '/');
    if (!slash) return 125;
    *slash = '\0';
    int n = snprintf(target, sizeof(target),
                     "%s/../../青屿模拟器.app/Contents/MacOS/qemu-system-aarch64", self);
    if (n < 0 || (size_t)n >= sizeof(target) || !realpath(target, resolved)) {
        perror("PlayerLauncher: resolve player");
        return 125;
    }
    argv[0] = resolved;
    execv(resolved, argv);
    perror("PlayerLauncher: start player");
    return 126;
}
