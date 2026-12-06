#import <CoreGraphics/CoreGraphics.h>
CGDirectDisplayID createQADisplay(int scale, bool fallback, bool *unavailable);
bool reconfigureQADisplay(int scale);
bool isQADisplay(CGDirectDisplayID display);
void destroyQADisplay(void);
pid_t qaResponsiblePID(void);
