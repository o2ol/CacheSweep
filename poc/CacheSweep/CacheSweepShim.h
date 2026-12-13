//
//  CacheSweepShim.h
//  CacheSweep
//
//  Minimal file-access shim built on the hotd0g escape.
//  GPL-3.0. hotd0g © 2026 Simon Münch (lostfnm).
//

#ifndef CacheSweepShim_h
#define CacheSweepShim_h

#import <Foundation/Foundation.h>

void cs_set_logger(void (^log)(NSString *line));

/// Connect to com.apple.siri.VoiceShortcuts.xpc and mint a read-write
/// sandbox extension for /private/var/mobile/Containers/Data/Application.
/// Returns { ok, path, tokenClass, entries, error }.
NSDictionary *cs_grant_containers(void);

#endif /* CacheSweepShim_h */
