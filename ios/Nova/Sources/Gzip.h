#import <Foundation/Foundation.h>

/// Inflate a gzip payload. Returns nil if zlib rejects the bytes.
NSData * _Nullable NovaGunzip(NSData * _Nonnull input);
