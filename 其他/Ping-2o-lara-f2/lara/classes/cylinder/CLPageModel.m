//
//  CLPageModel.m
//  lara-f2 — Cylinder port (MIT, ryannair05/Cylinder-Reborn)
//
//  Port of CylinderPageContext's staging/commit/restore semantics to pure
//  data. No SpringBoard or UIKit view objects are touched.
//

#import "CLPageModel.h"
#import <math.h>
#import <stdlib.h>

CGSize CLScreenSize = {390.0, 844.0};
CGFloat CLPerspectiveDistance = 1.0;

void CLUpdateScreenMetrics(CGSize screenSize)
{
    CLScreenSize = screenSize;
    CGFloat distance = (screenSize.width + screenSize.height) / 2.0;
    CLPerspectiveDistance = distance > 0 ? distance : 1.0;
}

static const CLDirtyFlags CLDirtyGeometry = CLDirtyTransform | CLDirtyPosition;

static void CLEntryRestore(CLEntry *entry, CLDirtyFlags flags)
{
    flags &= entry->dirty;
    entry->touched &= ~flags;
    if (!flags) return;
    if (flags & CLDirtyTransform) entry->writtenTransform = entry->savedTransform;
    if (flags & CLDirtyPosition) entry->writtenPosition = entry->savedPosition;
    if (flags & CLDirtyAlpha) entry->writtenAlpha = entry->savedAlpha;
    entry->dirty &= ~flags;
    entry->hasCachedFrame = NO;
}

static void CLEntryCommit(CLEntry *entry, CLDirtyFlags flags)
{
    flags &= entry->touched;

    if (flags & CLDirtyTransform) {
        entry->writtenTransform = entry->transform;
        if (CATransform3DEqualToTransform(entry->transform, entry->savedTransform)) {
            entry->dirty &= ~CLDirtyTransform;
        } else {
            entry->dirty |= CLDirtyTransform;
        }
    }
    if (flags & CLDirtyPosition) {
        entry->writtenPosition = entry->position;
        if (CGPointEqualToPoint(entry->position, entry->savedPosition)) {
            entry->dirty &= ~CLDirtyPosition;
        } else {
            entry->dirty |= CLDirtyPosition;
        }
    }
    if (flags & CLDirtyAlpha) {
        entry->writtenAlpha = entry->alpha;
        if (entry->alpha == entry->savedAlpha) {
            entry->dirty &= ~CLDirtyAlpha;
        } else {
            entry->dirty |= CLDirtyAlpha;
        }
    }
}

CATransform3D CLEntryCommittedTransform(CLEntry *entry)
{
    return (entry->dirty & CLDirtyTransform) ? entry->writtenTransform : entry->savedTransform;
}

CGPoint CLEntryCommittedPosition(CLEntry *entry)
{
    return (entry->dirty & CLDirtyPosition) ? entry->writtenPosition : entry->savedPosition;
}

CGFloat CLEntryCommittedAlpha(CLEntry *entry)
{
    return (entry->dirty & CLDirtyAlpha) ? entry->writtenAlpha : entry->savedAlpha;
}

/// Applies a CATransform3D (row-vector convention) to a point and divides by w.
static BOOL CLProjectPoint(CATransform3D t, CGPoint local, CGPoint *out)
{
    double x = local.x, y = local.y, z = 0.0;
    double ox = x * t.m11 + y * t.m21 + z * t.m31 + t.m41;
    double oy = x * t.m12 + y * t.m22 + z * t.m32 + t.m42;
    double ow = x * t.m14 + y * t.m24 + z * t.m34 + t.m44;
    if (fabs(ow) < 1e-12) return NO;
    out->x = ox / ow;
    out->y = oy / ow;
    return YES;
}

static CGRect CLEntryComputedFrame(CLEntry *entry, CATransform3D transform, CGPoint position)
{
    CGFloat w = entry->baseBoundsSize.width;
    CGFloat h = entry->baseBoundsSize.height;
    CGFloat ax = w * 0.5;
    CGFloat ay = h * 0.5;

    if (CATransform3DIsIdentity(transform)) {
        return CGRectMake(position.x - ax, position.y - ay, w, h);
    }

    CGPoint corners[4] = {
        { -ax, -ay }, { ax, -ay }, { ax, ay }, { -ax, ay }
    };
    double minX = INFINITY, minY = INFINITY, maxX = -INFINITY, maxY = -INFINITY;
    for (int i = 0; i < 4; i++) {
        CGPoint p = CGPointZero;
        if (!CLProjectPoint(transform, corners[i], &p)) continue;
        p.x += position.x;
        p.y += position.y;
        if (p.x < minX) minX = p.x;
        if (p.y < minY) minY = p.y;
        if (p.x > maxX) maxX = p.x;
        if (p.y > maxY) maxY = p.y;
    }
    if (!isfinite(minX) || !isfinite(minY) || !isfinite(maxX) || !isfinite(maxY)) {
        return CGRectMake(position.x - ax, position.y - ay, w, h);
    }
    return CGRectMake(minX, minY, maxX - minX, maxY - minY);
}

CGRect CLEntryCommittedFrame(CLEntry *entry)
{
    return CLEntryComputedFrame(entry, CLEntryCommittedTransform(entry), CLEntryCommittedPosition(entry));
}

CATransform3D CLEntryTransform(CLEntry *entry)
{
    if (entry->touched & CLDirtyTransform) return entry->transform;
    if (entry->dirty & CLDirtyTransform) return entry->savedTransform;
    return entry->savedTransform;
}

void CLEntrySetTransform(CLEntry *entry, CATransform3D transform)
{
    if (!(entry->touched & CLDirtyTransform)) {
        if (!(entry->dirty & CLDirtyTransform)) entry->savedTransform = CATransform3DIdentity;
        entry->touched |= CLDirtyTransform;
    }
    entry->transform = transform;
    entry->hasCachedFrame = NO;
}

CGPoint CLEntryPosition(CLEntry *entry)
{
    if (entry->touched & CLDirtyPosition) return entry->position;
    if (entry->dirty & CLDirtyPosition) return entry->savedPosition;
    return entry->savedPosition;
}

void CLEntrySetPosition(CLEntry *entry, CGPoint position)
{
    if (!(entry->touched & CLDirtyPosition)) {
        if (!(entry->dirty & CLDirtyPosition)) entry->savedPosition = entry->basePosition;
        entry->touched |= CLDirtyPosition;
    }
    entry->position = position;
    entry->hasCachedFrame = NO;
}

CGFloat CLEntryAlpha(CLEntry *entry)
{
    if (entry->touched & CLDirtyAlpha) return entry->alpha;
    if (entry->dirty & CLDirtyAlpha) return entry->savedAlpha;
    return entry->savedAlpha;
}

void CLEntrySetAlpha(CLEntry *entry, CGFloat alpha)
{
    if (!(entry->touched & CLDirtyAlpha)) {
        if (!(entry->dirty & CLDirtyAlpha)) entry->savedAlpha = 1.0;
        entry->touched |= CLDirtyAlpha;
    }
    entry->alpha = alpha;
}

CGRect CLEntryFrame(CLEntry *entry)
{
    if (!entry->hasCachedFrame) {
        if (!(entry->touched & CLDirtyGeometry)) {
            entry->cachedFrame = entry->baseFrame;
        } else {
            CLEntryRestore(entry, CLDirtyGeometry & ~entry->touched);
            CLEntryCommit(entry, CLDirtyGeometry);
            CATransform3D t = (entry->dirty & CLDirtyTransform) ? entry->writtenTransform : entry->savedTransform;
            CGPoint p = (entry->dirty & CLDirtyPosition) ? entry->writtenPosition : entry->savedPosition;
            entry->cachedFrame = CLEntryComputedFrame(entry, t, p);
        }
        entry->hasCachedFrame = YES;
        entry->hasCachedSize = NO;
    }
    return entry->cachedFrame;
}

static inline BOOL CLTransformIsPlanarScale(CATransform3D t)
{
    return t.m12 == 0 && t.m13 == 0 && t.m14 == 0 &&
           t.m21 == 0 && t.m23 == 0 && t.m24 == 0 &&
           t.m31 == 0 && t.m32 == 0 && t.m34 == 0 && t.m44 == 1;
}

CGSize CLEntrySize(CLEntry *entry)
{
    CGRect frame = CLEntryFrame(entry);
    if (!entry->hasCachedSize) {
        CATransform3D transform = CLEntryTransform(entry);
        if (CLTransformIsPlanarScale(transform) && fabs(transform.m11) > 1e-9 && fabs(transform.m22) > 1e-9) {
            CGSize bounds = entry->baseBoundsSize;
            entry->cachedSize = CGSizeMake(copysign(bounds.width, transform.m11),
                                           copysign(bounds.height, transform.m22));
        } else {
            double m11 = fabs(transform.m11) > 1e-9 ? transform.m11 : 1.0;
            double m22 = fabs(transform.m22) > 1e-9 ? transform.m22 : 1.0;
            entry->cachedSize = CGSizeMake(CGRectGetWidth(frame) / m11,
                                           CGRectGetHeight(frame) / m22);
        }
        entry->hasCachedSize = YES;
    }
    return entry->cachedSize;
}

void CLEntryLoadGridCoordinate(CLEntry *entry)
{
    // Grid coordinates are assigned when the synthetic page is built.
    if (!entry->hasGridCoordinate) {
        entry->hasGridCoordinate = YES;
        entry->row = 0;
        entry->column = 0;
    }
}

static inline void CLEntryBeginFrame(CLEntry *entry)
{
    entry->touched = 0;
    entry->hasCachedFrame = NO;
}

static inline void CLEntryFinishFrame(CLEntry *entry)
{
    CLEntryCommit(entry, entry->touched);
    CLEntryRestore(entry, entry->dirty & ~entry->touched);
    entry->touched = 0;
}

static void CLEntryAttach(CLEntry *entry, CLPageContext *context,
                          CGPoint center, CGSize size, BOOL isPage,
                          NSInteger row, NSInteger column)
{
    memset(entry, 0, sizeof(*entry));
    entry->context = context;
    entry->isPage = isPage;
    entry->baseBoundsSize = size;
    entry->basePosition = center;
    entry->baseFrame = CGRectMake(center.x - size.width / 2.0,
                                  center.y - size.height / 2.0,
                                  size.width, size.height);
    entry->transform = CATransform3DIdentity;
    entry->savedTransform = CATransform3DIdentity;
    entry->writtenTransform = CATransform3DIdentity;
    entry->position = center;
    entry->savedPosition = center;
    entry->writtenPosition = center;
    entry->alpha = 1.0;
    entry->savedAlpha = 1.0;
    entry->writtenAlpha = 1.0;
    entry->dirty = 0;
    entry->touched = 0;
    entry->hasGridCoordinate = YES;
    entry->row = row;
    entry->column = column;
    entry->hasCachedFrame = NO;
    entry->hasCachedSize = NO;
    entry->viewHandle = (CLHandle){ CLHandleKindView, entry };
    entry->layerHandle = (CLHandle){ CLHandleKindLayer, entry };
}

@implementation CLPageContext {
    double _pageWidth;
    double _pageHeight;
    NSUInteger _maximumIconCount;
    NSUInteger _maximumColumnCount;
    NSUInteger _maximumRowCount;
}

- (instancetype)initWithPageWidth:(double)width
                           height:(double)height
                          columns:(NSUInteger)columns
                             rows:(NSUInteger)rows
                        iconCount:(NSUInteger)iconCount
{
    if ((self = [super init])) {
        _pageWidth = width > 1 ? width : 390.0;
        _pageHeight = height > 1 ? height : 844.0;
        _maximumColumnCount = columns > 0 ? columns : 4;
        _maximumRowCount = rows > 0 ? rows : 6;
        _maximumIconCount = _maximumColumnCount * _maximumRowCount;
        if (_maximumIconCount < 1) _maximumIconCount = 1;

        _count = iconCount;
        _entries = calloc(_count ? _count : 1, sizeof(CLEntry));
        if (!_entries) abort();

        CLEntryAttach(&_page, self,
                      CGPointMake(_pageWidth / 2.0, _pageHeight / 2.0),
                      CGSizeMake(_pageWidth, _pageHeight),
                      YES, 0, 0);

        double cellW = _pageWidth / (double)_maximumColumnCount;
        double cellH = _pageHeight / (double)_maximumRowCount;
        double iconSide = MIN(cellW, cellH) * 0.62;
        if (iconSide < 36.0) iconSide = 36.0;
        if (iconSide > 72.0) iconSide = 72.0;
        CGSize iconSize = CGSizeMake(iconSide, iconSide);

        for (NSUInteger i = 0; i < _count; i++) {
            NSInteger row = (NSInteger)(i / _maximumColumnCount);
            NSInteger col = (NSInteger)(i % _maximumColumnCount);
            CGPoint center = CGPointMake((col + 0.5) * cellW, (row + 0.5) * cellH);
            CLEntryAttach(&_entries[i], self, center, iconSize, NO, row, col);
        }
    }
    return self;
}

- (void)dealloc
{
    free(_entries);
    _entries = NULL;
}

- (double)pageWidth { return _pageWidth; }
- (double)pageHeight { return _pageHeight; }
- (NSUInteger)maximumIconCount { return _maximumIconCount; }
- (NSUInteger)maximumColumnCount { return _maximumColumnCount; }
- (NSUInteger)maximumRowCount { return _maximumRowCount; }

- (void)prepareForFrame
{
    for (NSUInteger i = 0; i < _count; i++) CLEntryBeginFrame(&_entries[i]);
    CLEntryBeginFrame(&_page);
}

- (void)finishFrame
{
    for (NSUInteger i = 0; i < _count; i++) CLEntryFinishFrame(&_entries[i]);
    CLEntryFinishFrame(&_page);
}

- (void)restoreLayout
{
    for (NSUInteger i = 0; i < _count; i++) CLEntryRestore(&_entries[i], CLDirtyAll);
    CLEntryRestore(&_page, CLDirtyAll);
}

- (CLEntry *)iconEntriesWithCount:(NSUInteger *)count
{
    if (count) *count = _count;
    return _entries;
}

@end
