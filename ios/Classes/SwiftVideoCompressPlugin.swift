import Flutter
import AVFoundation
import CoreImage

public class SwiftVideoCompressPlugin: NSObject, FlutterPlugin {
    private let channelName = "video_compress"
    private var exporter: AVAssetExportSession? = nil
    private var assetReader: AVAssetReader? = nil
    private var assetWriter: AVAssetWriter? = nil
    private var stopCommand = false
    private let channel: FlutterMethodChannel
    private let avController = AvController()

    // Reuse CIContext across calls — creation is expensive
    private lazy var ciContext: CIContext = {
        CIContext(options: [
            .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!
        ])
    }()

    init(channel: FlutterMethodChannel) {
        self.channel = channel
    }

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "video_compress", binaryMessenger: registrar.messenger())
        let instance = SwiftVideoCompressPlugin(channel: channel)
        registrar.addMethodCallDelegate(instance, channel: channel)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let args = call.arguments as? Dictionary<String, Any>
        switch call.method {
        case "getByteThumbnail":
            let path = args!["path"] as! String
            let quality = args!["quality"] as! NSNumber
            let position = args!["position"] as! NSNumber
            getByteThumbnail(path, quality, position, result)
        case "getFileThumbnail":
            let path = args!["path"] as! String
            let quality = args!["quality"] as! NSNumber
            let position = args!["position"] as! NSNumber
            getFileThumbnail(path, quality, position, result)
        case "getMediaInfo":
            let path = args!["path"] as! String
            getMediaInfo(path, result)
        case "compressVideo":
            let path = args!["path"] as! String
            let quality = args!["quality"] as! NSNumber
            let deleteOrigin = args!["deleteOrigin"] as! Bool
            let startTime = args!["startTime"] as? Double
            let duration = args!["duration"] as? Double
            let includeAudio = args!["includeAudio"] as? Bool
            let frameRate = args!["frameRate"] as? Int
            compressVideo(path, quality, deleteOrigin, startTime, duration, includeAudio,
                          frameRate, result)
        case "cancelCompression":
            cancelCompression(result)
        case "deleteAllCache":
            Utility.deleteFile(Utility.basePath(), clear: true)
            result(true)
        case "setLogLevel":
            result(true)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func getBitMap(_ path: String,_ quality: NSNumber,_ position: NSNumber,_ result: FlutterResult)-> Data?  {
        let url = Utility.getPathUrl(path)
        let asset = avController.getVideoAsset(url)
        guard let track = avController.getTrack(asset) else { return nil }

        let assetImgGenerate = AVAssetImageGenerator(asset: asset)
        assetImgGenerate.appliesPreferredTrackTransform = true

        let timeScale = CMTimeScale(track.nominalFrameRate)
        let time = CMTimeMakeWithSeconds(Float64(truncating: position),preferredTimescale: timeScale)
        guard let img = try? assetImgGenerate.copyCGImage(at:time, actualTime: nil) else {
            return nil
        }
        let thumbnail = UIImage(cgImage: img)
        let compressionQuality = CGFloat(0.01 * Double(truncating: quality))
        return thumbnail.jpegData(compressionQuality: compressionQuality)
    }

    private func getByteThumbnail(_ path: String,_ quality: NSNumber,_ position: NSNumber,_ result: FlutterResult) {
        if let bitmap = getBitMap(path,quality,position,result) {
            result(bitmap)
        }
    }

    private func getFileThumbnail(_ path: String,_ quality: NSNumber,_ position: NSNumber,_ result: FlutterResult) {
        let fileName = Utility.getFileName(path)
        let url = Utility.getPathUrl("\(Utility.basePath())/\(fileName).jpg")
        Utility.deleteFile(path)
        if let bitmap = getBitMap(path,quality,position,result) {
            guard (try? bitmap.write(to: url)) != nil else {
                return result(FlutterError(code: channelName,message: "getFileThumbnail error",details: "getFileThumbnail error"))
            }
            result(Utility.excludeFileProtocol(url.absoluteString))
        }
    }

    // MARK: - HDR Detection

    private func isVideoHDR(track: AVAssetTrack) -> Bool {
        for i in 0..<track.formatDescriptions.count {
            let desc = track.formatDescriptions[i] as! CMFormatDescription
            if let extensions = CMFormatDescriptionGetExtensions(desc) as? [String: Any] {
                // Check transfer function for HDR indicators
                if let transferFunction = extensions[kCVImageBufferTransferFunctionKey as String] as? String {
                    if transferFunction == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) ||
                       transferFunction == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) {
                        return true
                    }
                }
                // Check color primaries for BT.2020
                if let colorPrimaries = extensions[kCVImageBufferColorPrimariesKey as String] as? String {
                    if colorPrimaries == (kCVImageBufferColorPrimaries_ITU_R_2020 as String) {
                        return true
                    }
                }
            }
        }
        return false
    }

    public func getMediaInfoJson(_ path: String)->[String : Any?] {
        let url = Utility.getPathUrl(path)
        let asset = avController.getVideoAsset(url)
        guard let track = avController.getTrack(asset) else { return [:] }

        let playerItem = AVPlayerItem(url: url)
        let metadataAsset = playerItem.asset

        let orientation = avController.getVideoOrientation(path)

        let title = avController.getMetaDataByTag(metadataAsset,key: "title")
        let author = avController.getMetaDataByTag(metadataAsset,key: "author")

        let duration = asset.duration.seconds * 1000
        let filesize = track.totalSampleDataLength

        let size = track.naturalSize.applying(track.preferredTransform)

        let width = abs(size.width)
        let height = abs(size.height)

        let isHdr = isVideoHDR(track: track)
        let frameRate = Double(track.nominalFrameRate)

        let dictionary = [
            "path":Utility.excludeFileProtocol(path),
            "title":title,
            "author":author,
            "width":width,
            "height":height,
            "duration":duration,
            "filesize":filesize,
            "orientation":orientation,
            "isHdr":isHdr,
            "frameRate":frameRate
            ] as [String : Any?]
        return dictionary
    }

    private func getMediaInfo(_ path: String,_ result: FlutterResult) {
        let json = getMediaInfoJson(path)
        let string = Utility.keyValueToJson(json)
        result(string)
    }


    @objc private func updateProgress(timer:Timer) {
        let asset = timer.userInfo as! AVAssetExportSession
        if(!stopCommand) {
            channel.invokeMethod("updateProgress", arguments: "\(String(describing: asset.progress * 100))")
        }
    }

    private func getExportPreset(_ quality: NSNumber)->String {
        switch(quality) {
        case 1:
            return AVAssetExportPresetLowQuality
        case 2:
            return AVAssetExportPresetMediumQuality
        case 3:
            return AVAssetExportPresetHighestQuality
        case 4:
            return AVAssetExportPreset640x480
        case 5:
            return AVAssetExportPreset960x540
        case 6:
            return AVAssetExportPreset1280x720
        case 7:
            return AVAssetExportPreset1920x1080
        default:
            return AVAssetExportPresetMediumQuality
        }
    }

    private func getComposition(_ isIncludeAudio: Bool,_ timeRange: CMTimeRange, _ sourceVideoTrack: AVAssetTrack)->AVAsset {
        let composition = AVMutableComposition()
        if !isIncludeAudio {
            let compressionVideoTrack = composition.addMutableTrack(withMediaType: AVMediaType.video, preferredTrackID: kCMPersistentTrackID_Invalid)
            compressionVideoTrack!.preferredTransform = sourceVideoTrack.preferredTransform
            try? compressionVideoTrack!.insertTimeRange(timeRange, of: sourceVideoTrack, at: CMTime.zero)
        } else {
            return sourceVideoTrack.asset!
        }

        return composition
    }

    // MARK: - HDR Compression via AVAssetReader/Writer with tone mapping

    private func compressHDRVideo(_ path: String,_ quality: NSNumber,_ deleteOrigin: Bool,
                                  _ includeAudio: Bool?,_ frameRate: Int?,
                                  _ result: @escaping FlutterResult) {
        let sourceUrl = Utility.getPathUrl(path)
        let sourceAsset = avController.getVideoAsset(sourceUrl)
        guard let sourceVideoTrack = avController.getTrack(sourceAsset) else {
            result(FlutterError(code: channelName, message: "Cannot read video track", details: nil))
            return
        }

        let uuid = NSUUID()
        let outputUrl = Utility.getPathUrl("\(Utility.basePath())/\(Utility.getFileName(path))\(uuid.uuidString).mp4")
        Utility.deleteFile(outputUrl.absoluteString)

        let isIncludeAudio = includeAudio ?? true

        // Use natural (untransformed) dimensions for encoding.
        // The preferredTransform is applied as metadata on the writer input
        // so the player rotates on display — the encoded pixels stay in natural orientation.
        let srcWidth = sourceVideoTrack.naturalSize.width
        let srcHeight = sourceVideoTrack.naturalSize.height

        var outWidth = srcWidth
        var outHeight = srcHeight
        let maxDimension: CGFloat = 1920.0
        if srcWidth > maxDimension || srcHeight > maxDimension {
            let scale = min(maxDimension / srcWidth, maxDimension / srcHeight)
            // Round to even numbers (required by H.264)
            outWidth = CGFloat(Int(srcWidth * scale) / 2 * 2)
            outHeight = CGFloat(Int(srcHeight * scale) / 2 * 2)
        }

        // Target frame rate
        let targetFrameRate = frameRate ?? 30
        let sourceFPS = sourceVideoTrack.nominalFrameRate
        let frameSkipInterval = max(1, Int(round(Double(sourceFPS) / Double(targetFrameRate))))

        // --- Reader setup ---
        guard let reader = try? AVAssetReader(asset: sourceAsset) else {
            result(FlutterError(code: channelName, message: "Cannot create AVAssetReader", details: nil))
            return
        }

        let readerVideoSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        let videoReaderOutput = AVAssetReaderTrackOutput(track: sourceVideoTrack, outputSettings: readerVideoSettings)
        videoReaderOutput.alwaysCopiesSampleData = false
        reader.add(videoReaderOutput)

        var audioReaderOutput: AVAssetReaderTrackOutput? = nil
        var outputSampleRate = 44100
        var outputChannelCount = 2
        if isIncludeAudio {
            let audioTracks = sourceAsset.tracks(withMediaType: .audio)
            // Spatial audio recordings carry a multichannel track next to a stereo
            // one, so prefer a track that needs no downmix.
            let audioTrack = audioTracks.first { (1...2).contains(audioFormat(of: $0)?.mChannelsPerFrame ?? 0) }
                ?? audioTracks.first
            if let audioTrack = audioTrack {
                if let format = audioFormat(of: audioTrack) {
                    outputSampleRate = Int(format.mSampleRate)
                    // AVAssetWriterInput throws an uncatchable NSException for more than
                    // two channels without AVChannelLayoutKey, so downmix to stereo.
                    outputChannelCount = min(max(Int(format.mChannelsPerFrame), 1), 2)
                }
                let audioSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVNumberOfChannelsKey: outputChannelCount
                ]
                let audioOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: audioSettings)
                audioOutput.alwaysCopiesSampleData = false
                reader.add(audioOutput)
                audioReaderOutput = audioOutput
            }
        }

        // --- Writer setup ---
        guard let writer = try? AVAssetWriter(outputURL: outputUrl, fileType: .mp4) else {
            result(FlutterError(code: channelName, message: "Cannot create AVAssetWriter", details: nil))
            return
        }

        // H.264 / BT.709 SDR output settings
        let videoWriterSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(outWidth),
            AVVideoHeightKey: Int(outHeight),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: calculateBitRate(width: outWidth, height: outHeight),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: targetFrameRate
            ]
        ]
        let videoWriterInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoWriterSettings)
        videoWriterInput.expectsMediaDataInRealTime = false

        // Apply orientation transform
        videoWriterInput.transform = sourceVideoTrack.preferredTransform

        let pixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(outWidth),
            kCVPixelBufferHeightKey as String: Int(outHeight)
        ]
        let pixelBufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoWriterInput,
            sourcePixelBufferAttributes: pixelBufferAttributes
        )
        writer.add(videoWriterInput)

        var audioWriterInput: AVAssetWriterInput? = nil
        if audioReaderOutput != nil {
            let audioWriterSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: outputSampleRate,
                AVNumberOfChannelsKey: outputChannelCount,
                AVEncoderBitRateKey: outputChannelCount > 1 ? 128000 : 64000
            ]
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioWriterSettings)
            audioInput.expectsMediaDataInRealTime = false
            writer.add(audioInput)
            audioWriterInput = audioInput
        }

        // Use the shared CIContext for HDR→SDR tone mapping
        let ciContext = self.ciContext

        // --- Start reading/writing ---
        guard reader.startReading() else {
            result(FlutterError(code: channelName, message: "Cannot start reading: \(reader.error?.localizedDescription ?? "unknown")", details: nil))
            return
        }
        guard writer.startWriting() else {
            result(FlutterError(code: channelName, message: "Cannot start writing: \(writer.error?.localizedDescription ?? "unknown")", details: nil))
            return
        }
        writer.startSession(atSourceTime: .zero)

        // Store for cancellation support
        self.assetReader = reader
        self.assetWriter = writer

        // Progress reporting
        let totalDuration = sourceAsset.duration.seconds
        var progressValue: Float = 0
        let timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self, !self.stopCommand else { return }
            self.channel.invokeMethod("updateProgress", arguments: "\(progressValue * 100)")
        }

        let processingQueue = DispatchQueue(label: "com.video_compress.hdr_processing")
        let audioQueue = DispatchQueue(label: "com.video_compress.audio_processing")
        let dispatchGroup = DispatchGroup()

        // --- Write video frames ---
        dispatchGroup.enter()
        videoWriterInput.requestMediaDataWhenReady(on: processingQueue) { [weak self] in
            guard let self = self else { return }
            var frameIndex = 0

            while videoWriterInput.isReadyForMoreMediaData && !self.stopCommand {
                // autoreleasepool ensures each frame's CIImage, pixel buffers, and
                // intermediate objects are freed per-iteration. Without this, 4K BGRA
                // frames (~33MB each) accumulate and hit the memory limit.
                let shouldExit = autoreleasepool { () -> Bool in
                    guard let sampleBuffer = videoReaderOutput.copyNextSampleBuffer() else {
                        videoWriterInput.markAsFinished()
                        dispatchGroup.leave()
                        return true
                    }

                    let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

                    // Frame rate control: skip frames to match target frame rate.
                    // Increment after check so first frame (index 0) is always kept.
                    let currentFrame = frameIndex
                    frameIndex += 1
                    if currentFrame % frameSkipInterval != 0 && frameSkipInterval > 1 {
                        return false
                    }

                    // Update progress
                    if totalDuration > 0 {
                        progressValue = Float(presentationTime.seconds / totalDuration)
                    }

                    guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                        return false
                    }

                    // Tone-map HDR→SDR via CIImage render through sRGB CIContext
                    var ciImage = CIImage(cvPixelBuffer: pixelBuffer)

                    // Scale down to output dimensions (e.g. 4K → 1080p).
                    // Without this, render() does a 1:1 pixel copy and crops.
                    let scaleX = outWidth / ciImage.extent.width
                    let scaleY = outHeight / ciImage.extent.height
                    if scaleX != 1.0 || scaleY != 1.0 {
                        ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
                    }

                    var outputPixelBuffer: CVPixelBuffer?
                    if let pool = pixelBufferAdaptor.pixelBufferPool {
                        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outputPixelBuffer)
                    }
                    // Fallback: create pixel buffer directly if pool is unavailable.
                    // This shouldn't normally fire — if it does, something is wrong with the writer state.
                    if outputPixelBuffer == nil {
                        print("[video_compress] WARNING: pixelBufferPool unavailable, creating buffer directly (frame \(currentFrame))")
                        let attrs: [String: Any] = [
                            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                            kCVPixelBufferWidthKey as String: Int(outWidth),
                            kCVPixelBufferHeightKey as String: Int(outHeight),
                            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
                        ]
                        CVPixelBufferCreate(nil, Int(outWidth), Int(outHeight),
                            kCVPixelFormatType_32BGRA, attrs as CFDictionary, &outputPixelBuffer)
                    }
                    guard let outBuffer = outputPixelBuffer else {
                        return false
                    }

                    // Render the CIImage into the output buffer.
                    // Because ciContext uses sRGB working color space, this performs
                    // automatic tone mapping from HDR (PQ/HLG + BT.2020) to SDR (BT.709).
                    ciContext.render(ciImage, to: outBuffer)

                    pixelBufferAdaptor.append(outBuffer, withPresentationTime: presentationTime)
                    return false
                }
                if shouldExit { return }
            }

            if self.stopCommand {
                videoWriterInput.markAsFinished()
                dispatchGroup.leave()
            }
        }

        // --- Write audio samples ---
        if let audioWriterInput = audioWriterInput, let audioReaderOutput = audioReaderOutput {
            dispatchGroup.enter()
            audioWriterInput.requestMediaDataWhenReady(on: audioQueue) { [weak self] in
                guard let self = self else { return }
                while audioWriterInput.isReadyForMoreMediaData && !self.stopCommand {
                    guard let sampleBuffer = audioReaderOutput.copyNextSampleBuffer() else {
                        audioWriterInput.markAsFinished()
                        dispatchGroup.leave()
                        return
                    }
                    audioWriterInput.append(sampleBuffer)
                }
                if self.stopCommand {
                    audioWriterInput.markAsFinished()
                    dispatchGroup.leave()
                }
            }
        }

        // --- Finalize on completion ---
        dispatchGroup.notify(queue: .main) { [weak self] in
            guard let self = self else { return }
            timer.invalidate()

            if self.stopCommand {
                self.stopCommand = false
                self.assetReader = nil
                self.assetWriter = nil
                reader.cancelReading()
                writer.cancelWriting()
                var json = self.getMediaInfoJson(path)
                json["isCancel"] = true
                let jsonString = Utility.keyValueToJson(json)
                result(jsonString)
                return
            }

            writer.finishWriting {
                DispatchQueue.main.async {
                    self.assetReader = nil
                    self.assetWriter = nil

                    if writer.status == .failed {
                        result(FlutterError(code: self.channelName,
                            message: "HDR compression failed: \(writer.error?.localizedDescription ?? "unknown")",
                            details: nil))
                        return
                    }

                    if deleteOrigin {
                        let fileManager = FileManager.default
                        if fileManager.fileExists(atPath: path) {
                            try? fileManager.removeItem(atPath: path)
                        }
                    }

                    var json = self.getMediaInfoJson(Utility.excludeEncoding(outputUrl.path))
                    json["isCancel"] = false
                    let jsonString = Utility.keyValueToJson(json)
                    result(jsonString)
                }
            }
        }
    }

    private func audioFormat(of track: AVAssetTrack) -> AudioStreamBasicDescription? {
        guard let formatDesc = track.formatDescriptions.first else { return nil }
        return CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc as! CMFormatDescription)?.pointee
    }

    private func calculateBitRate(width: CGFloat, height: CGFloat) -> Int {
        let pixels = Int(width * height)
        // ~5 Mbps for 1080p, scale proportionally
        let referenceBitRate = 5_000_000
        let referencePixels = 1920 * 1080
        return max(1_000_000, referenceBitRate * pixels / referencePixels)
    }

    private func compressVideo(_ path: String,_ quality: NSNumber,_ deleteOrigin: Bool,_ startTime: Double?,
                               _ duration: Double?,_ includeAudio: Bool?,_ frameRate: Int?,
                               _ result: @escaping FlutterResult) {
        let sourceVideoUrl = Utility.getPathUrl(path)
        let sourceVideoAsset = avController.getVideoAsset(sourceVideoUrl)
        guard let sourceVideoTrack = avController.getTrack(sourceVideoAsset) else {
            result(FlutterError(code: channelName, message: "Cannot read video track", details: nil))
            return
        }

        // Route HDR videos to the tone-mapping pipeline
        if isVideoHDR(track: sourceVideoTrack) {
            compressHDRVideo(path, quality, deleteOrigin, includeAudio, frameRate, result)
            return
        }

        // --- Existing SDR compression path (AVAssetExportSession) ---
        let sourceVideoType = "mp4"

        let uuid = NSUUID()
        let compressionUrl =
        Utility.getPathUrl("\(Utility.basePath())/\(Utility.getFileName(path))\(uuid.uuidString).\(sourceVideoType)")

        let timescale = sourceVideoAsset.duration.timescale
        let minStartTime = Double(startTime ?? 0)

        let videoDuration = sourceVideoAsset.duration.seconds
        let minDuration = Double(duration ?? videoDuration)
        let maxDurationTime = minStartTime + minDuration < videoDuration ? minDuration : videoDuration

        let cmStartTime = CMTimeMakeWithSeconds(minStartTime, preferredTimescale: timescale)
        let cmDurationTime = CMTimeMakeWithSeconds(maxDurationTime, preferredTimescale: timescale)
        let timeRange: CMTimeRange = CMTimeRangeMake(start: cmStartTime, duration: cmDurationTime)

        let isIncludeAudio = includeAudio != nil ? includeAudio! : true

        let session = getComposition(isIncludeAudio, timeRange, sourceVideoTrack)

        let exporter = AVAssetExportSession(asset: session, presetName: getExportPreset(quality))!

        exporter.outputURL = compressionUrl
        exporter.outputFileType = AVFileType.mp4
        exporter.shouldOptimizeForNetworkUse = true

        if frameRate != nil {
            let videoComposition = AVMutableVideoComposition(propertiesOf: sourceVideoAsset)
            videoComposition.frameDuration = CMTimeMake(value: 1, timescale: Int32(frameRate!))
            exporter.videoComposition = videoComposition
        }

        if !isIncludeAudio {
            exporter.timeRange = timeRange
        }

        Utility.deleteFile(compressionUrl.absoluteString)

        let timer = Timer.scheduledTimer(timeInterval: 0.1, target: self, selector: #selector(self.updateProgress),
                                         userInfo: exporter, repeats: true)

        exporter.exportAsynchronously(completionHandler: {
            timer.invalidate()
            if(self.stopCommand) {
                self.stopCommand = false
                var json = self.getMediaInfoJson(path)
                json["isCancel"] = true
                let jsonString = Utility.keyValueToJson(json)
                return result(jsonString)
            }
            if deleteOrigin {
                let fileManager = FileManager.default
                do {
                    if fileManager.fileExists(atPath: path) {
                        try fileManager.removeItem(atPath: path)
                    }
                    self.exporter = nil
                    self.stopCommand = false
                }
                catch let error as NSError {
                    print(error)
                }
            }
            var json = self.getMediaInfoJson(Utility.excludeEncoding(compressionUrl.path))
            json["isCancel"] = false
            let jsonString = Utility.keyValueToJson(json)
            result(jsonString)
        })
        self.exporter = exporter
    }

    private func cancelCompression(_ result: FlutterResult) {
        stopCommand = true
        exporter?.cancelExport()
        assetReader?.cancelReading()
        assetWriter?.cancelWriting()
        result("")
    }

}
