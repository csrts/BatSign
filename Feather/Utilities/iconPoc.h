//
//  iconPoc.h
//  Feather
//
//  Created by samsam on 1/14/26.
//

#ifndef iconPoc_h
#define iconPoc_h

@import UIKit;
@import ObjectiveC;

/// Renders the Home Screen icon for the bundle at `bundleURL`.
///
/// Safe to call from any thread: UIKit values (`scale`, `systemStyle`) are read
/// by the caller on the main thread and passed in, and calls into the private
/// IconServices API are serialised internally. Returns nil when the private
/// API is unavailable.
UIImage* _Nullable iconTest(NSURL * _Nonnull bundleURL, CGFloat scale, UIUserInterfaceStyle systemStyle);

#endif /* iconPoc_h */
