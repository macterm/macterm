#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Two methods of `NSTextFinderClient` that `NSTextView` has and that its
/// header does not declare. `MarkdownTextView` overrides them, so that Find
/// shows an image when it finds its alt text (issue 1043).
/// `MarkdownViewTests` checks that the text view has them.
@interface NSTextView (MactermTextFinder)
- (nullable NSArray<NSValue *> *)rectsForCharacterRange:(NSRange)range;
- (void)drawCharactersInRange:(NSRange)range forContentView:(NSView *)view;
@end

NS_ASSUME_NONNULL_END
