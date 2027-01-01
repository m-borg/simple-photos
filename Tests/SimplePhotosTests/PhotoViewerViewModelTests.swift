import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import SimplePhotos

@MainActor
final class PhotoViewerViewModelTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        let fm = FileManager.default
        tempDir = fm.temporaryDirectory.appendingPathComponent("SimplePhotosTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func createTestPNG(
        named name: String,
        width: Int = 320,
        height: Int = 200,
        fillColor: NSColor = NSColor(deviceRed: 0.95, green: 0.2, blue: 0.15, alpha: 1.0)
    ) throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            fillColor.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        let data = rep.representation(using: .png, properties: [:])!
        try data.write(to: url)
        return url
    }

    func testOpeningSingleImageAutoDiscoversAndNaturallySortsSiblings() throws {
        _ = try createTestPNG(named: "Photo_10.png")
        let target2 = try createTestPNG(named: "Photo_2.png")
        _ = try createTestPNG(named: "Photo_1.png")
        try "notes".write(to: tempDir.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)

        let vm = PhotoViewerViewModel()
        vm.open(urls: [target2])

        XCTAssertEqual(vm.imageURLs.count, 3)
        XCTAssertEqual(vm.imageURLs.map(\.lastPathComponent), ["Photo_1.png", "Photo_2.png", "Photo_10.png"])
        XCTAssertEqual(vm.currentIndex, 1, "Should start at Photo_2.png which was opened")
        XCTAssertEqual(vm.positionText, "2 / 3")
    }

    func testLeftRightNavigationWrapsAroundFolder() throws {
        let img1 = try createTestPNG(named: "A.png")
        _ = try createTestPNG(named: "B.png")
        _ = try createTestPNG(named: "C.png")

        let vm = PhotoViewerViewModel()
        vm.open(urls: [img1])
        XCTAssertEqual(vm.currentIndex, 0)

        vm.previousImage()
        XCTAssertEqual(vm.currentIndex, 2)
        XCTAssertEqual(vm.currentURL?.lastPathComponent, "C.png")

        vm.nextImage()
        XCTAssertEqual(vm.currentIndex, 0)
        XCTAssertEqual(vm.currentURL?.lastPathComponent, "A.png")

        vm.nextImage()
        XCTAssertEqual(vm.currentIndex, 1)
        XCTAssertEqual(vm.currentURL?.lastPathComponent, "B.png")
    }

    func testRotationPersistsInSessionAcrossNavigation() throws {
        let img1 = try createTestPNG(named: "first.png")
        _ = try createTestPNG(named: "second.png")

        let vm = PhotoViewerViewModel()
        vm.open(urls: [img1])

        XCTAssertEqual(vm.rotationDegrees, 0)
        vm.rotateRight()
        XCTAssertEqual(vm.rotationDegrees, 90)

        vm.nextImage()
        XCTAssertEqual(vm.rotationDegrees, 0)

        vm.previousImage()
        XCTAssertEqual(vm.rotationDegrees, 90)

        vm.rotateLeft()
        XCTAssertEqual(vm.rotationDegrees, 0)
    }

    func testZoomAndActualSizeToggle() throws {
        let img = try createTestPNG(named: "zoom.png", width: 2000, height: 1000)
        let vm = PhotoViewerViewModel()
        vm.open(urls: [img])
        vm.fitBaseScale = 0.5

        XCTAssertEqual(vm.zoomScale, 1.0)
        XCTAssertEqual(vm.zoomPercentageText, "Fit")
        XCTAssertEqual(vm.displayZoomPercentageText, "50%")

        vm.toggleActualSizeOrFit()
        XCTAssertEqual(vm.zoomScale, 2.0, accuracy: 0.01)
        XCTAssertEqual(vm.displayZoomPercentageText, "100%")

        vm.setDisplayZoomPercentage(200)
        XCTAssertEqual(vm.displayZoomPercentageText, "200%")

        vm.toggleActualSizeOrFit()
        XCTAssertEqual(vm.displayZoomPercentageText, "100%")

        vm.toggleActualSizeOrFit()
        XCTAssertEqual(vm.zoomScale, 1.0, accuracy: 0.01)
        XCTAssertEqual(vm.zoomPercentageText, "Fit")

        // Clicking Crop button immediately starts cropping with an active selection box
        XCTAssertFalse(vm.hasActiveSelection)
        vm.toggleCropMode()
        XCTAssertTrue(vm.hasActiveSelection)
        vm.toggleCropMode()
        XCTAssertFalse(vm.hasActiveSelection)
    }

    func testInteractiveCanvasActuallyRendersNonBlackImagePixels() throws {
        let vividRed = NSColor(deviceRed: 0.92, green: 0.14, blue: 0.12, alpha: 1.0)
        let imgURL = try createTestPNG(named: "vivid_red.png", width: 400, height: 300, fillColor: vividRed)

        let vm = PhotoViewerViewModel()
        vm.open(urls: [imgURL])
        vm.loadCurrentImageSynchronously()

        XCTAssertNotNil(vm.currentCGImage, "currentCGImage must be decoded")

        let canvas = InteractiveCanvasNSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        canvas.bind(to: vm)

        guard let bitmap = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) else {
            XCTFail("Failed to allocate bitmapImageRepForCachingDisplay")
            return
        }
        canvas.cacheDisplay(in: canvas.bounds, to: bitmap)

        // Sample pixel at the center of the canvas (300, 200)
        guard let centerColor = bitmap.colorAt(x: 300, y: 200)?.usingColorSpace(.deviceRGB) else {
            XCTFail("Could not read center pixel color")
            return
        }

        XCTAssertGreaterThan(centerColor.redComponent, 0.8, "Center pixel should be vivid red, not black!")
        XCTAssertLessThan(centerColor.greenComponent, 0.3)
        XCTAssertLessThan(centerColor.blueComponent, 0.3)
    }

    func testSingleWindowGuaranteeWhenOpeningFiles() throws {
        let img1 = try createTestPNG(named: "one.png")
        let img2 = try createTestPNG(named: "two.png")

        let delegate = AppDelegate()
        let w1 = delegate.ensureMainWindow()
        delegate.application(NSApplication.shared, open: [img1])
        let w2 = delegate.ensureMainWindow()
        delegate.application(NSApplication.shared, open: [img2])

        XCTAssertTrue(w1 === w2, "AppDelegate must always reuse the single mainWindow")
    }

    func testVideoFilesAreStrictlyExcludedFromFolderScan() throws {
        let img1 = try createTestPNG(named: "photo.png")
        let gif1 = try createTestPNG(named: "anim.gif")
        let webp1 = try createTestPNG(named: "anim.webp")
        try "fake-video".write(to: tempDir.appendingPathComponent("clip.mp4"), atomically: true, encoding: .utf8)
        try "fake-video".write(to: tempDir.appendingPathComponent("movie.mov"), atomically: true, encoding: .utf8)
        try "fake-video".write(to: tempDir.appendingPathComponent("video.webm"), atomically: true, encoding: .utf8)

        XCTAssertTrue(PhotoViewerViewModel.isSupportedImageFile(img1))
        XCTAssertTrue(PhotoViewerViewModel.isSupportedImageFile(gif1))
        XCTAssertTrue(PhotoViewerViewModel.isSupportedImageFile(webp1))
        XCTAssertFalse(PhotoViewerViewModel.isSupportedImageFile(tempDir.appendingPathComponent("clip.mp4")))
        XCTAssertFalse(PhotoViewerViewModel.isSupportedImageFile(tempDir.appendingPathComponent("movie.mov")))
        XCTAssertFalse(PhotoViewerViewModel.isSupportedImageFile(tempDir.appendingPathComponent("video.webm")))

        let vm = PhotoViewerViewModel()
        vm.open(urls: [img1])
        XCTAssertEqual(vm.imageURLs.map(\.lastPathComponent), ["anim.gif", "anim.webp", "photo.png"])
    }

    func testInvisibleLeftRightSideClickZones() throws {
        let canvas = InteractiveCanvasNSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))

        // Extreme left edge (0px and negative out-of-screen boundary) -> Previous
        XCTAssertEqual(canvas.navigationZone(for: NSPoint(x: 0, y: 350), isFullScreen: false), .leftPrevious)
        XCTAssertEqual(canvas.navigationZone(for: NSPoint(x: -1, y: 350), isFullScreen: true), .leftPrevious)
        XCTAssertEqual(canvas.navigationZone(for: NSPoint(x: 80, y: 350), isFullScreen: false), .leftPrevious)

        // Extreme right edge (width and width+1 out-of-screen boundary) -> Next
        XCTAssertEqual(canvas.navigationZone(for: NSPoint(x: 1000, y: 350), isFullScreen: false), .rightNext)
        XCTAssertEqual(canvas.navigationZone(for: NSPoint(x: 1001, y: 350), isFullScreen: true), .rightNext)
        XCTAssertEqual(canvas.navigationZone(for: NSPoint(x: 920, y: 350), isFullScreen: false), .rightNext)

        // Center click -> Center (drag / double-click fullscreen)
        XCTAssertEqual(canvas.navigationZone(for: NSPoint(x: 500, y: 350), isFullScreen: false), .center)
        // Top-left traffic light area in windowed mode -> Center (safe from accidental previous)
        XCTAssertEqual(canvas.navigationZone(for: NSPoint(x: 40, y: 680), isFullScreen: false), .center)
        // Top-left in fullscreen mode (no traffic lights) -> Left Previous
        XCTAssertEqual(canvas.navigationZone(for: NSPoint(x: 40, y: 680), isFullScreen: true), .leftPrevious)
    }

    func testAutomaticBackgroundColorMatchesImageEdgesSeamlessly() throws {
        // 1. Sage green square image (300x300) displayed in a wider 800x400 canvas
        let sageGreen = NSColor(srgbRed: 206.0 / 255.0, green: 211.0 / 255.0, blue: 200.0 / 255.0, alpha: 1.0)
        let imgURL = try createTestPNG(named: "sage_art.png", width: 300, height: 300, fillColor: sageGreen)

        let vm = PhotoViewerViewModel()
        vm.autoBackgroundColorEnabled = true
        vm.open(urls: [imgURL])
        vm.loadCurrentImageSynchronously()

        guard let detected = vm.detectedBackgroundColor?.usingColorSpace(.sRGB) else {
            XCTFail("Expected detectedBackgroundColor to be non-nil")
            return
        }
        XCTAssertEqual(detected.redComponent, 206.0 / 255.0, accuracy: 0.02)
        XCTAssertEqual(detected.greenComponent, 211.0 / 255.0, accuracy: 0.02)
        XCTAssertEqual(detected.blueComponent, 200.0 / 255.0, accuracy: 0.02)

        // Render wide 800x400 canvas and check the left pillarbox bar at x = 40, y = 200
        let canvas = InteractiveCanvasNSView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        canvas.bind(to: vm)
        guard let bitmap = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) else {
            XCTFail("Could not create bitmap")
            return
        }
        canvas.cacheDisplay(in: canvas.bounds, to: bitmap)

        guard let pillarboxColor = bitmap.colorAt(x: 40, y: 200)?.usingColorSpace(.sRGB) else {
            XCTFail("Could not sample pillarbox pixel")
            return
        }
        XCTAssertEqual(pillarboxColor.redComponent, 206.0 / 255.0, accuracy: 0.03)
        XCTAssertEqual(pillarboxColor.greenComponent, 211.0 / 255.0, accuracy: 0.03)
        XCTAssertEqual(pillarboxColor.blueComponent, 200.0 / 255.0, accuracy: 0.03)
    }

    func testDefaultAppManagerSupportedUTTypesExcludesVideos() throws {
        let types = DefaultAppManager.allSupportedImageUTTypes()
        let identifiers = Set(types.map(\.identifier))

        XCTAssertTrue(identifiers.contains("public.jpeg"))
        XCTAssertTrue(identifiers.contains("public.png"))
        XCTAssertTrue(identifiers.contains("com.compuserve.gif"))
        XCTAssertTrue(identifiers.contains("org.webmproject.webp"))
        XCTAssertFalse(identifiers.contains("public.mpeg-4"))
        XCTAssertFalse(identifiers.contains("com.apple.quicktime-movie"))
    }

    func testYandexImageSearchPreparationAndURLFormatting() throws {
        let imgURL = try createTestPNG(named: "large_art.png", width: 2000, height: 1000)
        let vm = PhotoViewerViewModel()
        vm.open(urls: [imgURL])
        vm.loadCurrentImageSynchronously()

        guard let cgImage = vm.currentCGImage else {
            XCTFail("Expected currentCGImage")
            return
        }

        guard let jpegData = YandexImageSearch.prepareJPEGData(from: cgImage, maxDimension: 512) else {
            XCTFail("Expected JPEG data to be encoded")
            return
        }
        XCTAssertGreaterThan(jpegData.count, 100)

        // Verify downscaled dimensions (2000x1000 -> 512x256)
        guard let decodedRep = NSBitmapImageRep(data: jpegData) else {
            XCTFail("Expected valid JPEG NSBitmapImageRep")
            return
        }
        XCTAssertEqual(decodedRep.pixelsWide, 512)
        XCTAssertEqual(decodedRep.pixelsHigh, 256)

        let searchURL = YandexImageSearch.buildSearchURL(
            uploadedImageURL: "https://avatars.mds.yandex.net/get-images-cbir/12345/orig"
        )
        XCTAssertEqual(
            searchURL?.absoluteString,
            "https://yandex.ru/images/search?rpt=imageview&url=https%3A%2F%2Favatars.mds.yandex.net%2Fget-images-cbir%2F12345%2Forig"
        )
    }

    func testPreviewStyleCropCreatesNewImageLeavingOriginalUntouched() throws {
        let imgURL = try createTestPNG(named: "crop_test.png", width: 400, height: 200)
        let vm = PhotoViewerViewModel()
        vm.open(urls: [imgURL])
        vm.loadCurrentImageSynchronously()

        XCTAssertEqual(vm.currentCGImage?.width, 400)
        XCTAssertEqual(vm.currentCGImage?.height, 200)
        XCTAssertFalse(vm.canUndoEdit)

        // Select middle 50% width x 50% height (200x100)
        vm.normalizedSelectionRect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        XCTAssertTrue(vm.hasActiveSelection)
        XCTAssertEqual(vm.selectedPixelDimensionsText, "200 × 100")

        vm.cropToSelection()
        vm.loadCurrentImageSynchronously()

        XCTAssertFalse(vm.hasActiveSelection)
        XCTAssertTrue(vm.canUndoEdit)
        XCTAssertEqual(vm.currentURL?.lastPathComponent, "crop_test_cropped.png")
        XCTAssertEqual(vm.currentCGImage?.width, 200)
        XCTAssertEqual(vm.currentCGImage?.height, 100)

        // Verify the original file on disk was NOT modified (still 400x200)
        let origData = try Data(contentsOf: imgURL)
        let origRep = NSBitmapImageRep(data: origData)
        XCTAssertEqual(origRep?.pixelsWide, 400)
        XCTAssertEqual(origRep?.pixelsHigh, 200)

        // Verify the new cropped file on disk is 200x100
        let croppedURL = tempDir.appendingPathComponent("crop_test_cropped.png")
        let croppedData = try Data(contentsOf: croppedURL)
        let croppedRep = NSBitmapImageRep(data: croppedData)
        XCTAssertEqual(croppedRep?.pixelsWide, 200)
        XCTAssertEqual(croppedRep?.pixelsHigh, 100)

        // Undo the crop (⌘Z) and verify we return to the untouched 400x200 original
        vm.undoLastEdit()
        vm.loadCurrentImageSynchronously()
        XCTAssertFalse(vm.canUndoEdit)
        XCTAssertEqual(vm.currentURL?.lastPathComponent, "crop_test.png")
        XCTAssertEqual(vm.currentCGImage?.width, 400)
        XCTAssertEqual(vm.currentCGImage?.height, 200)
    }

    func testShiftDragConstrainsSelectionToExactPixelSquare() throws {
        // Rectangular 400x200 image displayed at 1:1 (imageRect = 400x200)
        let imageRect = CGRect(x: 0, y: 0, width: 400, height: 200)
        let startNorm = CGPoint(x: 0.1, y: 0.1) // (40, 20) in view/pixel coords

        // Drag to (180, 90) -> dx = 140, dy = 70. With Shift held, desiredSide = 140,
        // clamped by available vertical space (200 - 20 = 180) -> 140x140 square!
        let normSquare = InteractiveCanvasNSView.computeSelectionNormalizedRect(
            from: startNorm,
            currentViewPt: NSPoint(x: 180, y: 90),
            imageRect: imageRect,
            constrainToSquare: true
        )

        let pixelW = round(normSquare.width * 400.0)
        let pixelH = round(normSquare.height * 200.0)
        XCTAssertEqual(pixelW, 140, accuracy: 0.5)
        XCTAssertEqual(pixelH, 140, accuracy: 0.5, "Shift-drag must produce a true 1:1 pixel square even on rectangular images")
    }

    func testInlineFilenameRenamingPreservesExtensionAndRenamesFileOnDisk() throws {
        let origURL = try createTestPNG(named: "old_name.png", width: 100, height: 100)
        let vm = PhotoViewerViewModel()
        vm.open(urls: [origURL])
        vm.loadCurrentImageSynchronously()

        vm.beginRenamingCurrentImage()
        XCTAssertTrue(vm.isRenamingFilename)
        XCTAssertEqual(vm.renameDraftText, "old_name")
        XCTAssertEqual(vm.currentFileExtensionWithDot, ".png")

        let ok = vm.commitRenameCurrentImage(to: "new_custom_title")
        XCTAssertTrue(ok)
        XCTAssertFalse(vm.isRenamingFilename)
        XCTAssertEqual(vm.currentURL?.lastPathComponent, "new_custom_title.png")
        XCTAssertEqual(vm.metadata.filename, "new_custom_title.png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("new_custom_title.png").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: origURL.path))
    }

    func testDirectoryWithImageExtensionIsIgnoredByFolderScan() throws {
        let validImg = try createTestPNG(named: "real_photo.png")
        let fakeFolder = tempDir.appendingPathComponent("folder_named.jpg", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeFolder, withIntermediateDirectories: true)

        let scanned = PhotoViewerViewModel.scanImagesInDirectory(tempDir)
        XCTAssertEqual(scanned.map(\.lastPathComponent), [validImg.lastPathComponent])
    }

    func testYandexJPEGConversionCompositesTransparencyOverWhiteNotBlack() throws {
        let transparentURL = try createTestPNG(
            named: "transparent.png",
            width: 100,
            height: 100,
            fillColor: NSColor(deviceRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.0)
        )
        let vm = PhotoViewerViewModel()
        vm.open(urls: [transparentURL])
        vm.loadCurrentImageSynchronously()

        guard let cg = vm.currentCGImage,
              let jpegData = YandexImageSearch.prepareJPEGData(from: cg),
              let rep = NSBitmapImageRep(data: jpegData),
              let pixel = rep.colorAt(x: 50, y: 50)?.usingColorSpace(.sRGB) else {
            XCTFail("Expected valid JPEG rep")
            return
        }
        XCTAssertGreaterThan(pixel.redComponent, 0.95)
        XCTAssertGreaterThan(pixel.greenComponent, 0.95)
        XCTAssertGreaterThan(pixel.blueComponent, 0.95)
    }

    func testTrashingCroppedFileClearsStaleUndoEntry() throws {
        let imgURL = try createTestPNG(named: "orig.png", width: 200, height: 200)
        let vm = PhotoViewerViewModel()
        vm.open(urls: [imgURL])
        vm.loadCurrentImageSynchronously()

        vm.normalizedSelectionRect = CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5)
        vm.cropToSelection()
        XCTAssertTrue(vm.canUndoEdit)
        XCTAssertEqual(vm.currentURL?.lastPathComponent, "orig_cropped.png")

        vm.moveCurrentImageToTrash()
        XCTAssertFalse(vm.canUndoEdit)
    }

    func testRenamedImageMetadataStaysUpdatedAcrossNavigation() throws {
        let firstURL = try createTestPNG(named: "a_first.png", width: 100, height: 100)
        _ = try createTestPNG(named: "b_second.png", width: 100, height: 100)

        let vm = PhotoViewerViewModel()
        vm.open(urls: [firstURL])
        vm.loadCurrentImageSynchronously()

        vm.beginRenamingCurrentImage()
        XCTAssertTrue(vm.commitRenameCurrentImage(to: "a_renamed"))
        XCTAssertEqual(vm.metadata.filename, "a_renamed.png")

        // Navigate to second image and back — cache must reflect new filename/path
        vm.nextImage()
        vm.loadCurrentImageSynchronously()
        XCTAssertEqual(vm.metadata.filename, "b_second.png")

        vm.previousImage()
        vm.loadCurrentImageSynchronously()
        XCTAssertEqual(vm.metadata.filename, "a_renamed.png")
        XCTAssertEqual(vm.metadata.filePath, tempDir.appendingPathComponent("a_renamed.png").standardizedFileURL.path)
    }

    func testCropOrStartCropModeCropsWhenSelectionActive() throws {
        let imgURL = try createTestPNG(named: "cmdk_crop.png", width: 400, height: 200)
        let vm = PhotoViewerViewModel()
        vm.open(urls: [imgURL])
        vm.loadCurrentImageSynchronously()

        // No selection -> starts crop mode with default selection box
        vm.cropOrStartCropMode()
        XCTAssertTrue(vm.hasActiveSelection)

        // Selection active -> crops to a new file instead of clearing selection
        vm.normalizedSelectionRect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        vm.cropOrStartCropMode()
        vm.loadCurrentImageSynchronously()

        XCTAssertFalse(vm.hasActiveSelection)
        XCTAssertEqual(vm.currentURL?.lastPathComponent, "cmdk_crop_cropped.png")
        XCTAssertEqual(vm.currentCGImage?.width, 200)
        XCTAssertEqual(vm.currentCGImage?.height, 100)
    }

    func testAnimatedGIFPlaybackAdvancesFrames() throws {
        // Create a 3-frame animated GIF (red, green, blue) with 0.05s frame delay
        let gifURL = tempDir.appendingPathComponent("anim_test.gif")
        let staticURL = try createTestPNG(named: "z_static.png", width: 40, height: 40, fillColor: .white)
        let colors: [NSColor] = [.red, .green, .blue]
        guard let dest = CGImageDestinationCreateWithURL(gifURL as CFURL, UTType.gif.identifier as CFString, colors.count, nil) else {
            XCTFail("Could not create GIF destination")
            return
        }
        let fileProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ]
        CGImageDestinationSetProperties(dest, fileProps as CFDictionary)
        let frameProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: 0.05,
                kCGImagePropertyGIFUnclampedDelayTime: 0.05
            ]
        ]
        for color in colors {
            let size = NSSize(width: 40, height: 40)
            let img = NSImage(size: size)
            img.lockFocus()
            color.setFill()
            NSRect(origin: .zero, size: size).fill()
            img.unlockFocus()
            var rect = NSRect(origin: .zero, size: size)
            guard let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
                XCTFail("Could not create frame CGImage")
                return
            }
            CGImageDestinationAddImage(dest, cg, frameProps as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let vm = PhotoViewerViewModel()
        vm.open(urls: [gifURL, staticURL])

        // Pump run loop for async load + multiple frames
        var seenPointers = Set<ObjectIdentifier>()
        var seenColors = Set<String>()
        let deadline = Date().addingTimeInterval(0.6)
        while Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
            if let cg = vm.currentCGImage {
                seenPointers.insert(ObjectIdentifier(cg))
                var px = [UInt8](repeating: 0, count: 4)
                if let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    ctx.draw(cg, in: CGRect(x: -20, y: -20, width: cg.width, height: cg.height))
                    seenColors.insert("\(px[0]/64)-\(px[1]/64)-\(px[2]/64)")
                }
            }
        }
        XCTAssertTrue(vm.metadata.isAnimated)
        XCTAssertEqual(vm.metadata.frameCount, 3)
        XCTAssertEqual(seenPointers.count, 3, "GIF playback must cycle through all 3 decoded frames")
        XCTAssertEqual(seenColors.count, 3, "GIF playback must render all 3 distinct frame colors")

        // Navigating to a static image must stop animation
        vm.nextImage()
        vm.loadCurrentImageSynchronously()
        let staticCG = vm.currentCGImage.map(ObjectIdentifier.init)
        let stopDeadline = Date().addingTimeInterval(0.25)
        while Date() < stopDeadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        XCTAssertEqual(vm.currentCGImage.map(ObjectIdentifier.init), staticCG, "Animation timer must stop after leaving GIF")
    }

    func testPhotoshopScriptGenerationEscapesPathsAndFallsBackSafely() {
        let inputPath = "/tmp/my \"quoted\" folder/café's photo.png"
        let outputPath = "/tmp/out\\dir/result_nobg.png"

        let jsx = PhotoshopBackgroundRemover.buildExtendScript(inputPath: inputPath, outputPath: outputPath)
        XCTAssertTrue(jsx.contains(#"new File("/tmp/my \"quoted\" folder/café's photo.png")"#))
        XCTAssertTrue(jsx.contains(#"new File("/tmp/out\\dir/result_nobg.png")"#))
        XCTAssertTrue(jsx.contains(#"stringIDToTypeID("removeBackground")"#))
        XCTAssertTrue(jsx.contains(#"stringIDToTypeID("autoCutout")"#))
        XCTAssertTrue(jsx.contains("SaveOptions.DONOTSAVECHANGES"))

        let appleScript = PhotoshopBackgroundRemover.buildAppleScript(
            appPath: "/Applications/Adobe Photoshop 2026/Adobe Photoshop 2026.app",
            scriptPath: "/tmp/a \"quoted\" script.jsx"
        )
        XCTAssertTrue(appleScript.contains(#"POSIX file "/tmp/a \"quoted\" script.jsx""#))
        XCTAssertTrue(appleScript.contains(#"tell application "/Applications/Adobe Photoshop 2026/Adobe Photoshop 2026.app""#))
        XCTAssertTrue(appleScript.contains("do javascript file jsxFile"))
        XCTAssertFalse(appleScript.contains("activate"), "Photoshop script must not steal focus with activate")

        let quitScript = PhotoshopBackgroundRemover.buildQuitAppleScript(
            appPath: "/Applications/Adobe Photoshop 2026/Adobe Photoshop 2026.app"
        )
        XCTAssertTrue(quitScript.contains("if (count of documents) is 0 then"))
        XCTAssertTrue(quitScript.contains("quit"))
    }

    func testPhotoshopVersionSupportAcrossPastAndFutureReleases() {
        XCTAssertFalse(PhotoshopBackgroundRemover.isSupportedVersion("18.1.0"))
        XCTAssertFalse(PhotoshopBackgroundRemover.isSupportedVersion("19.0.0"))
        XCTAssertTrue(PhotoshopBackgroundRemover.isSupportedVersion("19.1.0"))
        XCTAssertTrue(PhotoshopBackgroundRemover.isSupportedVersion("21.0.0"))
        XCTAssertTrue(PhotoshopBackgroundRemover.isSupportedVersion("27.1.0"))
        XCTAssertTrue(PhotoshopBackgroundRemover.isSupportedVersion("35.0.0"))
        XCTAssertTrue(PhotoshopBackgroundRemover.isSupportedVersion(nil))

        XCTAssertEqual(
            PhotoshopBackgroundRemover.compareVersions(
                PhotoshopBackgroundRemover.parseVersion("27.1.0"),
                PhotoshopBackgroundRemover.parseVersion("28.0.0")
            ),
            .orderedAscending
        )
        XCTAssertEqual(
            PhotoshopBackgroundRemover.compareVersions(
                PhotoshopBackgroundRemover.parseVersion("22.5.1"),
                PhotoshopBackgroundRemover.parseVersion("22.5.0")
            ),
            .orderedDescending
        )
    }

    func testUndoRevertsFlipAndRotationTransforms() throws {
        // Create a 200x100 PNG with red left half and blue right half so flip & rotate are verifiable on disk
        let imgURL = tempDir.appendingPathComponent("transform.png")
        let size = NSSize(width: 200, height: 100)
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: 100, height: 100).fill()
        NSColor.blue.setFill()
        NSRect(x: 100, y: 0, width: 100, height: 100).fill()
        img.unlockFocus()
        var rect = NSRect(origin: .zero, size: size)
        guard let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let dest = CGImageDestinationCreateWithURL(imgURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            XCTFail("Failed to create test PNG")
            return
        }
        CGImageDestinationAddImage(dest, cg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let originalData = try Data(contentsOf: imgURL)

        let vm = PhotoViewerViewModel()
        vm.open(urls: [imgURL])
        vm.loadCurrentImageSynchronously()
        let origW = try XCTUnwrap(vm.currentCGImage?.width)
        let origH = try XCTUnwrap(vm.currentCGImage?.height)

        XCTAssertFalse(vm.canUndoEdit)
        XCTAssertFalse(vm.isFlippedHorizontally)
        XCTAssertEqual(vm.rotationDegrees, 0)

        // Flip persists to disk immediately
        vm.toggleFlipHorizontal()
        XCTAssertTrue(vm.canUndoEdit)
        XCTAssertFalse(vm.isFlippedHorizontally, "Transform should be baked to disk")
        XCTAssertNotEqual(try Data(contentsOf: imgURL), originalData)

        // Rotate persists to disk (dimensions swap WxH -> HxW)
        vm.rotateRight()
        let reopened = PhotoViewerViewModel()
        reopened.open(urls: [imgURL])
        reopened.loadCurrentImageSynchronously()
        XCTAssertEqual(reopened.currentCGImage?.width, origH)
        XCTAssertEqual(reopened.currentCGImage?.height, origW)

        // First undo reverts rotation (back to WxH flipped)
        vm.undoLastEdit()
        XCTAssertEqual(vm.currentCGImage?.width, origW)
        XCTAssertEqual(vm.currentCGImage?.height, origH)
        XCTAssertTrue(vm.canUndoEdit)

        // Second undo restores exact original bytes on disk
        vm.undoLastEdit()
        XCTAssertFalse(vm.canUndoEdit)
        XCTAssertEqual(try Data(contentsOf: imgURL), originalData)
    }

    func testGIFFlipAndRotateStayNonDestructive() throws {
        let gifURL = tempDir.appendingPathComponent("keep_me.gif")
        guard let dest = CGImageDestinationCreateWithURL(gifURL as CFURL, UTType.gif.identifier as CFString, 2, nil) else {
            XCTFail("Could not create GIF destination")
            return
        }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary
        for color in [NSColor.red, NSColor.green] {
            let size = NSSize(width: 40, height: 40)
            let img = NSImage(size: size)
            img.lockFocus()
            color.setFill()
            NSRect(origin: .zero, size: size).fill()
            img.unlockFocus()
            var rect = NSRect(origin: .zero, size: size)
            guard let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
                XCTFail("Could not build GIF frame")
                return
            }
            CGImageDestinationAddImage(dest, cg, frameProps)
        }
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let originalBytes = try Data(contentsOf: gifURL)

        let vm = PhotoViewerViewModel()
        vm.open(urls: [gifURL])
        vm.loadCurrentImageSynchronously()

        vm.toggleFlipHorizontal()
        vm.rotateRight()
        XCTAssertTrue(vm.isFlippedHorizontally)
        XCTAssertEqual(vm.rotationDegrees, 90)
        XCTAssertEqual(try Data(contentsOf: gifURL), originalBytes, "GIF file on disk must remain untouched")

        vm.undoLastEdit()
        XCTAssertEqual(vm.rotationDegrees, 0)
        XCTAssertTrue(vm.isFlippedHorizontally)
        vm.undoLastEdit()
        XCTAssertFalse(vm.isFlippedHorizontally)
    }
}
