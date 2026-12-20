#pragma once
// App-only bridging header. The official SDK supplies these headers at build time.
#import <ABLLink.h>
#import <ABLLinkSettingsViewController.h>

static inline UIViewController * _Nonnull EchoelLinkSettings(ABLLinkRef _Nonnull link) {
    return [ABLLinkSettingsViewController instance:link];
}
