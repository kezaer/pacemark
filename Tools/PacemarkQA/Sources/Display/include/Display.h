#import <CoreGraphics/CoreGraphics.h>
CGDirectDisplayID createQADisplay(int scale, bool *unavailable);
bool isQADisplay(CGDirectDisplayID display);
void destroyQADisplay(void);
pid_t qaResponsiblePID(void);
