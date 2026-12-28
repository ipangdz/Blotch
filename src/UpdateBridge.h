#pragma once
#import <Foundation/Foundation.h>
@protocol ANUpdateBridge <NSObject>
- (BOOL)start;
- (void)check;
@property BOOL automatic;
@end
