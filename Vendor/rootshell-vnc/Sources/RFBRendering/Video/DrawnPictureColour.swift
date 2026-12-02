import CoreGraphics
import CoreVideo

/// The colours of a High Performance picture that has been drawn again:
/// one made from the decoder's picture, or stitched from several.
///
/// A Mac sends its screen as Display P3, so a picture drawn from what it
/// sent is drawn as Display P3 too, which keeps every colour that arrived.
/// It matters as much that the picture says so. A display layer shows a
/// picture that says nothing as if its numbers were the display's own, and
/// Core Image reads a picture by what it says, whatever was drawn into it.
public enum DrawnPictureColour {
    /// What a drawn picture is drawn in.
    public static let space = CGColorSpace(name: CGColorSpace.displayP3)
        ?? CGColorSpaceCreateDeviceRGB()

    /// Says of a BGRA picture drawn in ``space`` that its numbers are
    /// Display P3's. Anything it said of its colours before, such as what
    /// was carried over from the picture it was drawn from, is replaced.
    ///
    /// It is said the way a decoder says it, by the primaries and the
    /// transfer function, which a display layer, Core Image and
    /// VideoToolbox all read. A colour space attached as well says the
    /// same thing a second time, and a display layer was seen to act on
    /// both: on a display that is not Display P3 the picture was brought
    /// to the display's colours twice.
    public static func mark(_ picture: CVPixelBuffer) {
        CVBufferRemoveAttachment(picture, kCVImageBufferYCbCrMatrixKey)
        CVBufferSetAttachment(
            picture, kCVImageBufferColorPrimariesKey,
            kCVImageBufferColorPrimaries_P3_D65, .shouldPropagate)
        CVBufferSetAttachment(
            picture, kCVImageBufferTransferFunctionKey,
            kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        CVBufferRemoveAttachment(picture, kCVImageBufferCGColorSpaceKey)
    }
}
