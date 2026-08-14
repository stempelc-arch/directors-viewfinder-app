//
//  UIImage+Orientation.swift
//  DirectorsViewfinder
//
//  Bakes the EXIF orientation into pixel data so UIGraphics draws correctly.
//

import UIKit

extension UIImage {
    /// Returns a new image with orientation baked into the pixel buffer (.up).
    /// Without this, images captured from AVFoundation have an orientation tag
    /// that gets ignored when drawn into a CGContext, causing rotation issues.
    func normalizedOrientation() -> UIImage {
        guard imageOrientation != .up else { return self }
        UIGraphicsBeginImageContextWithOptions(size, false, scale)
        defer { UIGraphicsEndImageContext() }
        draw(in: CGRect(origin: .zero, size: size))
        return UIGraphicsGetImageFromCurrentImageContext() ?? self
    }
}
