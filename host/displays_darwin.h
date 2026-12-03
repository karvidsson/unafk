#include <stdint.h>

typedef struct {
	uint32_t id;
	double x, y, w, h; // position and size in points, global coordinates
	int pw, ph;        // size in pixels
	int main;
	int virt;
	int seen; // the Mac's own screens show this (virtual) one
} QRDisplay;

int qrListDisplays(QRDisplay *out, int max);
uint32_t qrAddVirtual(int w, int h);
int qrRemoveVirtual(uint32_t id);
int qrSetMain(uint32_t id);
// Makes the Mac's own screens show the virtual screen id, so its desktop and
// windows are all on it. qrRelease undoes that.
int qrGather(uint32_t id);
int qrRelease(uint32_t id);
uint32_t qrMainDisplay(void);
