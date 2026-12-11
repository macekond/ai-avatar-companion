#import "Gzip.h"
#import <zlib.h>
#import <string.h>

NSData *NovaGunzip(NSData *input) {
    if (input.length == 0) return nil;
    z_stream stream;
    memset(&stream, 0, sizeof(stream));
    if (inflateInit2(&stream, 16 + MAX_WBITS) != Z_OK) return nil;

    stream.next_in = (Bytef *)input.bytes;
    stream.avail_in = (uInt)input.length;

    NSUInteger capacity = input.length * 2;
    if (capacity < 4096) capacity = 4096;
    NSMutableData *output = [NSMutableData dataWithLength:capacity];
    NSUInteger written = 0;
    int status = Z_OK;
    while (status == Z_OK) {
        if (written >= output.length) {
            [output increaseLengthBy:output.length];
        }
        stream.next_out = ((Bytef *)output.mutableBytes) + written;
        stream.avail_out = (uInt)(output.length - written);
        status = inflate(&stream, Z_NO_FLUSH);
        written = (NSUInteger)stream.total_out;
        if (status != Z_OK && status != Z_STREAM_END) {
            inflateEnd(&stream);
            return nil;
        }
    }
    inflateEnd(&stream);
    [output setLength:written];
    return output;
}
