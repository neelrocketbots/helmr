// helmr-launcher: the program a runner's launch agent starts. launchd starts it in the runner's
// folder (the plist's WorkingDirectory), and it replaces itself with that folder's runsvc.sh, so
// the runner keeps the same process and handles launchd's signals as it would if started directly.
//
// It exists only so the agent's program is signed by Helmr's team: macOS lists a launch agent
// under its app in System Settings > Login Items only when its program is signed by the same
// team as the app. runsvc.sh is an unsigned script, so it was listed as "runsvc.sh" from an
// unknown developer. It runs nothing but ./runsvc.sh and takes no arguments.

#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(void) {
    char *const arguments[] = {"./runsvc.sh", NULL};
    execv(arguments[0], arguments);
    fprintf(stderr, "helmr-launcher: could not start ./runsvc.sh: %s\n", strerror(errno));
    return 127;
}
