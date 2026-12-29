//
//  CLPageModel.h
//  lara-f2 — Cylinder port (MIT, ryannair05/Cylinder-Reborn)
//
//  Pure in-process model of a SpringBoard icon page, ported from Cylinder's
//  CylinderPageContext (tweak/CylinderPageContext.{h,m}) without UIKit/SB
//  view pointers. Used by the embedded Lua runtime to evaluate the bundled
//  Cylinder effects and by the SwiftUI page preview.
//

#ifndef CLPAGEMODEL_H
#define CLPAGEMODEL_H

#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>

@class CLPageContext;

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(uint8_t, CLHandleKind) {
    CLHandleKindView,
    CLHandleKindLayer,
};

typedef NS_OPTIONS(uint8_t, CLDirtyFlags) {
    CLDirtyTransform = 1 << 0,
    CLDirtyPosition  = 1 << 1,
    CLDirtyAlpha     = 1 << 2,
    CLDirtyAll       = CLDirtyTransform | CLDirtyPosition | CLDirtyAlpha,
};

typedef struct CLEntry CLEntry;

/// Lua receives the address of one of these as light userdata (same contract
/// as Cylinder's CylinderHandle).
typedef struct CLHandle {
    CLHandleKind kind;
    CLEntry *entry;
} CLHandle;

/// One view Cylinder may modify during a frame: the page itself or an icon.
struct CLEntry {
    __unsafe_unretained CLPageContext *context;
    BOOL isPage;

    // Values the current frame has staged, committed once when the frame finishes.
    CATransform3D transform;
    CGPoint position;
    CGFloat alpha;
    // Values committed while the property is dirty.
    CATransform3D writtenTransform;
    CGPoint writtenPosition;
    CGFloat writtenAlpha;
    // Pre-Cylinder values, captured when a property is first staged.
    CATransform3D savedTransform;
    CGPoint savedPosition;
    CGFloat savedAlpha;

    // Synthetic base geometry (replaces SpringBoard's view/layer).
    CGRect baseFrame;
    CGPoint basePosition;
    CGSize baseBoundsSize;

    CLDirtyFlags dirty;
    CLDirtyFlags touched;

    BOOL hasGridCoordinate;
    NSInteger row;
    NSInteger column;

    BOOL hasCachedFrame;
    CGRect cachedFrame;
    BOOL hasCachedSize;
    CGSize cachedSize;

    CLHandle viewHandle;
    CLHandle layerHandle;
};

/// Per-page state for one preview/scroll session. Mirrors CylinderPageContext's
/// staged/committed/dirty semantics so scripts observe the same frame values.
@interface CLPageContext : NSObject {
@public
    CLEntry _page;
    CLEntry *_entries;
    NSUInteger _count;
}

@property (nonatomic, readonly) double pageWidth;
@property (nonatomic, readonly) double pageHeight;
@property (nonatomic, readonly) NSUInteger maximumIconCount;
@property (nonatomic, readonly) NSUInteger maximumColumnCount;
@property (nonatomic, readonly) NSUInteger maximumRowCount;

- (instancetype)initWithPageWidth:(double)width
                           height:(double)height
                          columns:(NSUInteger)columns
                             rows:(NSUInteger)rows
                        iconCount:(NSUInteger)iconCount;

- (void)prepareForFrame;
- (void)finishFrame;
- (void)restoreLayout;
- (CLEntry *)iconEntriesWithCount:(NSUInteger *)count;

@end

CATransform3D CLEntryTransform(CLEntry *entry);
void CLEntrySetTransform(CLEntry *entry, CATransform3D transform);
CGPoint CLEntryPosition(CLEntry *entry);
void CLEntrySetPosition(CLEntry *entry, CGPoint position);
CGFloat CLEntryAlpha(CLEntry *entry);
void CLEntrySetAlpha(CLEntry *entry, CGFloat alpha);
CGRect CLEntryFrame(CLEntry *entry);
CGSize CLEntrySize(CLEntry *entry);
/// Committed (display) values after finishFrame, independent of the frame cache.
CATransform3D CLEntryCommittedTransform(CLEntry *entry);
CGPoint CLEntryCommittedPosition(CLEntry *entry);
CGFloat CLEntryCommittedAlpha(CLEntry *entry);
CGRect CLEntryCommittedFrame(CLEntry *entry);
void CLEntryLoadGridCoordinate(CLEntry *entry);

extern CGSize CLScreenSize;
extern CGFloat CLPerspectiveDistance;
void CLUpdateScreenMetrics(CGSize screenSize);

NS_ASSUME_NONNULL_END

#endif /* CLPAGEMODEL_H */
