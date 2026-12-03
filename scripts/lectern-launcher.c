// Retains the old Lectern MCP launch path without inheriting the GUI bundle.
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    char executable[PATH_MAX];
    uint32_t size = sizeof executable;
    if (argc < 1 || _NSGetExecutablePath(executable, &size) != 0) {
        fputs("Lectern: cannot locate the MCP launcher.\n", stderr);
        return 1;
    }

    char *slash = strrchr(executable, '/');
    if (!slash) {
        fputs("Lectern: cannot locate the MCP helper.\n", stderr);
        return 1;
    }
    *slash = '\0';

    char helper[PATH_MAX];
    int written = snprintf(helper, sizeof helper,
        "%s/../Helpers/LecternMCP.app/Contents/MacOS/lectern", executable);
    if (written < 0 || (size_t)written >= sizeof helper) {
        fputs("Lectern: the MCP helper path is too long.\n", stderr);
        return 1;
    }

    argv[0] = helper;
    execv(helper, argv);
    perror("Lectern: cannot start the MCP helper");
    return 1;
}
