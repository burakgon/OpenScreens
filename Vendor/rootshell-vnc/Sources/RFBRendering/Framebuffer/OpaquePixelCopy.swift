import Accelerate
import RFBRenderingC

/// Copies framebuffer pixels to where a display reads them, making each one
/// opaque on the way.
///
/// A framebuffer's fourth byte is padding, and many servers send it as zero.
/// A display surface reads that byte as alpha, so it is set in the same pass
/// that moves the pixels: one walk over the memory, not two.
enum OpaquePixelCopy {
    /// 32-bit pixels, blue first, whose fourth byte is padding.
    static func copyBGRX(
        from source: UnsafeMutableRawPointer,
        bytesPerRow sourceBytesPerRow: Int,
        to target: UnsafeMutableRawPointer,
        bytesPerRow targetBytesPerRow: Int,
        width: Int,
        height: Int
    ) {
        var sourceBuffer = vImage_Buffer(
            data: source,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: sourceBytesPerRow)
        var targetBuffer = vImage_Buffer(
            data: target,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: targetBytesPerRow)
        // The mask's lowest bit is the fourth byte of each pixel. One
        // thread: updates are applied one after another on a queue that has
        // better things to wait for than a thread pool.
        vImageOverwriteChannelsWithScalar_ARGB8888(
            255, &sourceBuffer, &targetBuffer, 0x1,
            vImage_Flags(kvImageDoNotTile))
    }

    /// 16-bit pixels of five bits a colour, as a server sends them when
    /// asked for thousands of colours.
    static func expandXRGB1555(
        from source: UnsafeMutableRawPointer,
        bytesPerRow sourceBytesPerRow: Int,
        to target: UnsafeMutableRawPointer,
        bytesPerRow targetBytesPerRow: Int,
        width: Int,
        height: Int
    ) {
        for row in 0 ..< height {
            rfb_expand_xrgb1555_to_bgra(
                target.advanced(by: row * targetBytesPerRow)
                    .assumingMemoryBound(to: UInt32.self),
                source.advanced(by: row * sourceBytesPerRow)
                    .assumingMemoryBound(to: UInt16.self),
                width)
        }
    }
}
