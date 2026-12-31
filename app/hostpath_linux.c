#include <stdio.h>
#include "hostpath.h"

int64_t hostconfig_dir(hs_out out) {
    const char *xdg = getenv("XDG_CONFIG_HOME");
    if (xdg && *xdg) return host_copy_config_dir(out, xdg, "/gooswan");
    return host_copy_config_dir(out, getenv("HOME"), "/.config/gooswan");
}

/* XDG_PICTURES_DIR from ~/.config/user-dirs.dirs, else ~/Pictures. */
int64_t hostpictures_dir(hs_out out) {
    const char *home = getenv("HOME");
    if (!home || !*home) return 0;
    const char *xdg_config = getenv("XDG_CONFIG_HOME");
    char dirs_path[4096];
    if (xdg_config && *xdg_config) {
        snprintf(dirs_path, sizeof(dirs_path), "%s/user-dirs.dirs", xdg_config);
    } else {
        snprintf(dirs_path, sizeof(dirs_path), "%s/.config/user-dirs.dirs", home);
    }
    FILE *file = fopen(dirs_path, "r");
    if (file) {
        char line[4096];
        while (fgets(line, sizeof(line), file)) {
            const char *prefix = "XDG_PICTURES_DIR=";
            if (strncmp(line, prefix, strlen(prefix)) != 0) continue;
            char *value = line + strlen(prefix);
            if (*value == '"') value++;
            char *end = value + strlen(value);
            while (end > value && (end[-1] == '\n' || end[-1] == '\r' || end[-1] == '"')) *--end = '\0';
            if (!*value) break;
            char expanded[4096];
            if (strncmp(value, "$HOME", 5) == 0) {
                snprintf(expanded, sizeof(expanded), "%s%s/gooswan", home, value + 5);
            } else if (value[0] == '/') {
                snprintf(expanded, sizeof(expanded), "%s/gooswan", value);
            } else {
                break;
            }
            fclose(file);
            return hs_copy(out, expanded);
        }
        fclose(file);
    }
    return host_copy_config_dir(out, home, "/Pictures/gooswan");
}
