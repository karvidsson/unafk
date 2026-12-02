#include <stdint.h>

// Runs the menu bar app on the calling (main) thread. Does not return.
void uiRun(const char *bundleID);
// Shows a notification that needs no answer.
void uiNotify(const char *title, const char *body);
// The name macOS shows for a screen, or an empty string if it is not known.
void uiScreenName(uint32_t id, char *out, int max);
