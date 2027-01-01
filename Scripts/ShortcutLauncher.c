// Lightweight launcher embedded inside per-app macOS shortcut bundles.
// Delegates the target device/package URL to QingYu (Island) and exits immediately.
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <unistd.h>

static void trim_newline(char *s) {
    size_t n = strlen(s);
    while (n > 0 && (s[n - 1] == '\n' || s[n - 1] == '\r')) {
        s[--n] = '\0';
    }
}

int main(void) {
    char self_path[PATH_MAX];
    char cfg_path[PATH_MAX];
    uint32_t size = sizeof(self_path);
    if (_NSGetExecutablePath(self_path, &size) != 0) return 125;

    char *slash = strrchr(self_path, '/');
    if (!slash) return 125;
    *slash = '\0';

    int written = snprintf(cfg_path, sizeof(cfg_path), "%s/../Resources/launch.cfg", self_path);
    if (written < 0 || (size_t)written >= sizeof(cfg_path)) return 125;

    FILE *fp = fopen(cfg_path, "r");
    if (!fp) {
        perror("ShortcutLauncher: open launch.cfg");
        return 125;
    }

    char base_url[2048] = {0};
    char host_app[PATH_MAX] = {0};
    char bundle_id[256] = {0};

    if (!fgets(base_url, sizeof(base_url), fp)) {
        fclose(fp);
        return 125;
    }
    if (!fgets(host_app, sizeof(host_app), fp)) host_app[0] = '\0';
    if (!fgets(bundle_id, sizeof(bundle_id), fp)) bundle_id[0] = '\0';
    fclose(fp);

    trim_newline(base_url);
    trim_newline(host_app);
    trim_newline(bundle_id);

    if (strncmp(base_url, "island://launch?", 16) != 0) {
        fprintf(stderr, "ShortcutLauncher: invalid launch URL\n");
        return 125;
    }
    if (bundle_id[0] == '\0') {
        snprintf(bundle_id, sizeof(bundle_id), "local.island.Android");
    }

    struct timeval tv;
    gettimeofday(&tv, NULL);
    char final_url[2304];
    int ulen = snprintf(final_url, sizeof(final_url), "%s&nonce=%ld_%d",
                        base_url, (long)tv.tv_sec, (int)tv.tv_usec);
    if (ulen < 0 || (size_t)ulen >= sizeof(final_url)) return 125;

    if (host_app[0] != '\0' && access(host_app, F_OK) == 0) {
        char *const args[] = {"open", "-a", host_app, final_url, NULL};
        execv("/usr/bin/open", args);
    } else {
        char *const args[] = {"open", "-b", bundle_id, final_url, NULL};
        execv("/usr/bin/open", args);
    }

    perror("ShortcutLauncher: open");
    return 126;
}
