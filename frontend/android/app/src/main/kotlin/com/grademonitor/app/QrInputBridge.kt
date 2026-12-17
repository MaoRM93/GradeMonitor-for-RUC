package com.grademonitor.app

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.ImageFormat
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraAccessException
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.ImageReader
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Size
import android.view.Surface
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * 二维码图片输入桥（通道 `grademonitor/qr_input`）。
 *
 * 接入方式（由 lead 在 MainActivity.configureFlutterEngine 中调用）：
 *   QrInputBridge.attach(this, flutterEngine)
 *
 * 方法：
 * - pickImage: 打开系统图片选择器（ACTION_OPEN_DOCUMENT / Photo Picker）选单张图片，
 *   返回 {bytes: ByteArray, name: String, mime: String}；取消返回 null。
 * - capturePhoto: 申请 CAMERA 权限后调用 ACTION_IMAGE_CAPTURE 拍照，返回同上；
 *   用户取消返回 null；无相机/拒权返回 error code permissionDenied / noCamera。
 * - readClipboardImage: Android 不支持从剪贴板读位图，返回 FlutterError(code: unsupported)。
 * - setTorch: 返回 false。
 *
 * 需在 AndroidManifest.xml 增加 `<uses-permission android:name="android.permission.CAMERA" />`；
 * 不声明 `<uses-feature android.hardware.camera android:required="false"/>`。
 * 不新增任何 Gradle 依赖：仅用 Activity / FileProvider / 系统 Intent。
 */
object QrInputBridge {
    const val CHANNEL_NAME = "grademonitor/qr_input"
    private const val REQ_PICK = 0x5101
    private const val REQ_CAMERA_PERMISSION = 0x5102
    private const val REQ_CAPTURE = 0x5103
    private const val MAX_BYTES = 64 * 1024 * 1024

    private var activity: Activity? = null
    private var channel: MethodChannel? = null
    private var textureRegistry: TextureRegistry? = null
    private var pendingPickResult: MethodChannel.Result? = null
    private var pendingCaptureResult: MethodChannel.Result? = null
    private var pendingPhotoFile: File? = null
    private var pendingPermissionGranted: (() -> Unit)? = null
    private var pendingPermissionDenied: (() -> Unit)? = null

    private val cameraToken = AtomicInteger(0)
    private var cameraThread: HandlerThread? = null
    private var cameraHandler: Handler? = null
    private var textureEntry: TextureRegistry.SurfaceTextureEntry? = null
    private var previewSurface: Surface? = null
    private var imageReader: ImageReader? = null
    private var cameraDevice: CameraDevice? = null
    private var captureSession: CameraCaptureSession? = null
    private var previewRequestBuilder: CaptureRequest.Builder? = null
    private var activeCameraId: String? = null
    private var activeHasFlash: Boolean = false
    private var activeAfModes: IntArray = IntArray(0)
    private var torchEnabled: Boolean = false

    private val frameLock = Any()
    private var latestGrayFrame: ByteArray? = null
    private var latestFrameWidth: Int = 0
    private var latestFrameHeight: Int = 0
    private var lastFrameCopiedMs: Long = 0L

    fun attach(activity: Activity, engine: FlutterEngine) {
        this.activity = activity
        this.textureRegistry = engine.renderer
        val ch = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_NAME)
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "pickImage" -> pickImage(activity, result)
                "capturePhoto" -> capturePhoto(activity, result)
                "readClipboardImage" -> result.error("unsupported", "当前平台不支持读取剪贴板图片", null)
                "startCameraPreview" -> startCameraPreview(activity, result)
                "acquireCameraFrame" -> acquireCameraFrame(result)
                "stopCameraPreview" -> stopCameraPreview(result)
                "setTorch" -> setTorch(activity, call.argument<Boolean>("on") == true, result)
                else -> result.notImplemented()
            }
        }
    }

    /** 由 MainActivity.onActivityResult 转发（由 lead 接入；不转发时无法返回结果）。 */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQ_PICK && requestCode != REQ_CAPTURE) return false
        if (requestCode == REQ_PICK) {
            val result = pendingPickResult ?: return true
            pendingPickResult = null
            if (resultCode != Activity.RESULT_OK || data == null) {
                result.success(null)
                return true
            }
            val uri = data.data
            if (uri == null) {
                result.error("unreadable", "未选择图片", null)
                return true
            }
            deliverUri(uri, result)
            return true
        }
        // 拍照结果。
        val result = pendingCaptureResult ?: return true
        pendingCaptureResult = null
        val file = pendingPhotoFile
        pendingPhotoFile = null
        if (resultCode != Activity.RESULT_OK) {
            file?.delete()
            result.success(null)
            return true
        }
        val mainHandler = Handler(Looper.getMainLooper())
        val validFile = if (file != null && file.exists() && file.length() > 0L) file else null
        if (validFile == null) {
            file?.delete()
        }
        val target = validFile ?: data?.extras?.get("data")?.let { bitmap ->
            // 兜底：少数相机忽略 EXTRA_OUTPUT，将 Bitmap 放回 bundle。
            val cache = activity?.cacheDir
            if (cache == null) {
                mainHandler.post { result.error("unreadable", "无法读取拍摄结果", null) }
                return true
            }
            val tmp = File(cache, "qr_capture_thumb.jpg")
            try {
                FileOutputStream(tmp).use { out ->
                    @Suppress("DEPRECATION")
                    val bmp = bitmap as? android.graphics.Bitmap ?: throw IllegalStateException("no bitmap")
                    bmp.compress(android.graphics.Bitmap.CompressFormat.JPEG, 92, out)
                }
                tmp
            } catch (t: Throwable) {
                mainHandler.post { result.error("unreadable", "无法读取拍摄结果", null) }
                return true
            }
        }
        if (target == null) {
            result.error("unreadable", "无法读取拍摄结果", null)
            return true
        }
        replyFile(target, "camera.jpg", "image/jpeg", result) { target.delete() }
        return true
    }

    /** 由 MainActivity.onRequestPermissionsResult 转发；返回 true 表示已消费。 */
    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != REQ_CAMERA_PERMISSION) return false
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        val ok = pendingPermissionGranted
        val denied = pendingPermissionDenied
        pendingPermissionGranted = null
        pendingPermissionDenied = null
        if (granted) ok?.invoke() else denied?.invoke()
        return true
    }

    /** Activity onDestroy 时释放。 */
    fun dispose() {
        stopCameraInternal()
        pendingPickResult = null
        pendingCaptureResult = null
        pendingPermissionGranted = null
        pendingPermissionDenied = null
        pendingPhotoFile?.delete()
        pendingPhotoFile = null
        channel?.setMethodCallHandler(null)
        textureRegistry = null
        activity = null
    }

    private fun startCameraPreview(act: Activity, result: MethodChannel.Result) {
        val hasCamera = act.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)
        if (!hasCamera) {
            result.error("noCamera", "未检测到可用相机", null)
            return
        }
        if (act.checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            pendingPermissionDenied?.invoke()
            pendingPermissionGranted = { openLiveCamera(act, result) }
            pendingPermissionDenied = {
                result.error("permissionDenied", "未授予相机权限", null)
            }
            act.requestPermissions(arrayOf(Manifest.permission.CAMERA), REQ_CAMERA_PERMISSION)
            return
        }
        openLiveCamera(act, result)
    }

    @SuppressLint("MissingPermission")
    private fun openLiveCamera(act: Activity, result: MethodChannel.Result) {
        stopCameraInternal()
        val token = cameraToken.incrementAndGet()
        val registry = textureRegistry
        if (registry == null) {
            result.error("unsupported", "渲染器未就绪", null)
            return
        }
        val cameraManager = act.getSystemService(Context.CAMERA_SERVICE) as? CameraManager
        if (cameraManager == null) {
            result.error("noCamera", "相机服务不可用", null)
            return
        }
        val cameraId = selectCameraId(cameraManager)
        if (cameraId == null) {
            result.error("noCamera", "未检测到可用相机", null)
            return
        }

        val characteristics: CameraCharacteristics
        try {
            characteristics = cameraManager.getCameraCharacteristics(cameraId)
        } catch (t: Throwable) {
            result.error("noCamera", "无法读取相机参数", null)
            return
        }

        val hasFlash = characteristics.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
        val sensorOrientation = characteristics.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
        val lensFacing = characteristics.get(CameraCharacteristics.LENS_FACING) ?: CameraCharacteristics.LENS_FACING_BACK
        val afModes = characteristics.get(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES) ?: IntArray(0)
        val quarterTurns = computeQuarterTurns(act, sensorOrientation, lensFacing)

        val streamMap = characteristics.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
        val previewSize = chooseSize(streamMap?.getOutputSizes(SurfaceTexture::class.java), 1280, 960, Size(1280, 720))
        val analysisSize = chooseSize(streamMap?.getOutputSizes(ImageFormat.YUV_420_888), 960, 720, Size(640, 480))

        val thread = HandlerThread("qr_camera").apply { start() }
        val handler = Handler(thread.looper)
        val entry = registry.createSurfaceTexture()
        entry.surfaceTexture().setDefaultBufferSize(previewSize.width, previewSize.height)
        val surface = Surface(entry.surfaceTexture())
        val reader = ImageReader.newInstance(analysisSize.width, analysisSize.height, ImageFormat.YUV_420_888, 2)

        cameraThread = thread
        cameraHandler = handler
        textureEntry = entry
        previewSurface = surface
        imageReader = reader
        activeCameraId = cameraId
        activeHasFlash = hasFlash
        activeAfModes = afModes
        torchEnabled = false

        reader.setOnImageAvailableListener({ r ->
            val image = r.acquireLatestImage() ?: return@setOnImageAvailableListener
            try {
                if (cameraToken.get() != token) return@setOnImageAvailableListener
                val now = SystemClock.elapsedRealtime()
                val shouldCopy = synchronized(frameLock) {
                    latestGrayFrame == null || now - lastFrameCopiedMs >= 100L
                }
                if (!shouldCopy) return@setOnImageAvailableListener
                val gray = extractYPlane(image) ?: return@setOnImageAvailableListener
                synchronized(frameLock) {
                    latestGrayFrame = gray
                    latestFrameWidth = image.width
                    latestFrameHeight = image.height
                    lastFrameCopiedMs = now
                }
            } catch (_: Throwable) {
                // 单帧异常忽略，继续下一帧。
            } finally {
                image.close()
            }
        }, handler)

        val replied = AtomicBoolean(false)
        fun replyError(code: String, msg: String) {
            if (replied.compareAndSet(false, true)) {
                postError(result, code, msg)
            }
        }

        try {
            cameraManager.openCamera(
                cameraId,
                object : CameraDevice.StateCallback() {
                    override fun onOpened(camera: CameraDevice) {
                        if (cameraToken.get() != token) {
                            camera.close()
                            return
                        }
                        cameraDevice = camera
                        try {
                            val builder = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                                addTarget(surface)
                                addTarget(reader.surface)
                                applyPreviewModes(this, afModes, hasFlash, torchEnabled)
                            }
                            previewRequestBuilder = builder
                            @Suppress("DEPRECATION")
                            camera.createCaptureSession(
                                listOf(surface, reader.surface),
                                object : CameraCaptureSession.StateCallback() {
                                    override fun onConfigured(session: CameraCaptureSession) {
                                        if (cameraToken.get() != token) {
                                            session.close()
                                            return
                                        }
                                        captureSession = session
                                        try {
                                            session.setRepeatingRequest(builder.build(), null, handler)
                                            if (replied.compareAndSet(false, true)) {
                                                postSuccess(
                                                    result,
                                                    mapOf(
                                                        "textureId" to entry.id(),
                                                        "width" to previewSize.width,
                                                        "height" to previewSize.height,
                                                        "quarterTurns" to quarterTurns,
                                                        "torchAvailable" to hasFlash,
                                                    ),
                                                )
                                            }
                                        } catch (t: Throwable) {
                                            stopCameraInternal()
                                            replyError("noCamera", "无法启动相机预览")
                                        }
                                    }

                                    override fun onConfigureFailed(session: CameraCaptureSession) {
                                        stopCameraInternal()
                                        replyError("noCamera", "相机预览配置失败")
                                    }
                                },
                                handler,
                            )
                        } catch (t: Throwable) {
                            stopCameraInternal()
                            replyError("noCamera", "无法创建相机预览")
                        }
                    }

                    override fun onDisconnected(camera: CameraDevice) {
                        camera.close()
                        if (cameraToken.get() == token) {
                            stopCameraInternal()
                            replyError("noCamera", "相机连接已断开")
                        }
                    }

                    override fun onError(camera: CameraDevice, error: Int) {
                        camera.close()
                        if (cameraToken.get() == token) {
                            stopCameraInternal()
                            replyError("noCamera", "相机打开失败")
                        }
                    }
                },
                handler,
            )
        } catch (se: SecurityException) {
            stopCameraInternal()
            replyError("permissionDenied", "未授予相机权限")
        } catch (t: Throwable) {
            stopCameraInternal()
            replyError("noCamera", "无法打开相机")
        }
    }

    private fun acquireCameraFrame(result: MethodChannel.Result) {
        val frame: Triple<ByteArray, Int, Int>? = synchronized(frameLock) {
            val bytes = latestGrayFrame
            if (bytes == null) {
                null
            } else {
                latestGrayFrame = null
                Triple(bytes, latestFrameWidth, latestFrameHeight)
            }
        }
        if (frame == null) {
            result.success(null)
            return
        }
        result.success(
            mapOf(
                "bytes" to frame.first,
                "width" to frame.second,
                "height" to frame.third,
            ),
        )
    }

    private fun stopCameraPreview(result: MethodChannel.Result) {
        stopCameraInternal()
        result.success(null)
    }

    private fun setTorch(act: Activity, on: Boolean, result: MethodChannel.Result) {
        val session = captureSession
        val builder = previewRequestBuilder
        val handler = cameraHandler
        if (session != null && cameraDevice != null && builder != null) {
            if (!activeHasFlash) {
                torchEnabled = false
                result.success(false)
                return
            }
            try {
                torchEnabled = on
                applyPreviewModes(builder, activeAfModes, activeHasFlash, torchEnabled)
                session.setRepeatingRequest(builder.build(), null, handler)
                result.success(true)
            } catch (_: Throwable) {
                torchEnabled = false
                result.success(false)
            }
            return
        }

        // 预览未打开时兜底通过 CameraManager 控制闪光灯。
        val cameraManager = act.getSystemService(Context.CAMERA_SERVICE) as? CameraManager
        val camId = activeCameraId ?: cameraManager?.let { selectFlashCameraId(it) }
        if (cameraManager == null || camId == null) {
            torchEnabled = false
            result.success(false)
            return
        }
        if (!on) {
            torchEnabled = false
            try {
                cameraManager.setTorchMode(camId, false)
            } catch (_: Throwable) {
            }
            result.success(true)
            return
        }
        try {
            cameraManager.setTorchMode(camId, true)
            torchEnabled = true
            result.success(true)
        } catch (_: Throwable) {
            torchEnabled = false
            result.success(false)
        }
    }

    private fun stopCameraInternal() {
        cameraToken.incrementAndGet()
        torchEnabled = false
        try {
            captureSession?.close()
        } catch (_: Throwable) {
        }
        captureSession = null
        previewRequestBuilder = null
        try {
            cameraDevice?.close()
        } catch (_: Throwable) {
        }
        cameraDevice = null
        try {
            imageReader?.close()
        } catch (_: Throwable) {
        }
        imageReader = null
        try {
            previewSurface?.release()
        } catch (_: Throwable) {
        }
        previewSurface = null
        val entryToRelease = textureEntry
        textureEntry = null
        if (entryToRelease != null) {
            if (Looper.myLooper() == Looper.getMainLooper()) {
                try {
                    entryToRelease.release()
                } catch (_: Throwable) {
                }
            } else {
                mainHandler.post {
                    try {
                        entryToRelease.release()
                    } catch (_: Throwable) {
                    }
                }
            }
        }
        cameraThread?.quitSafely()
        cameraThread = null
        cameraHandler = null
        activeCameraId = null
        activeHasFlash = false
        activeAfModes = IntArray(0)
        synchronized(frameLock) {
            latestGrayFrame = null
            latestFrameWidth = 0
            latestFrameHeight = 0
            lastFrameCopiedMs = 0L
        }
    }

    private fun applyPreviewModes(
        builder: CaptureRequest.Builder,
        afModes: IntArray,
        hasFlash: Boolean,
        torchOn: Boolean,
    ) {
        builder.set(CaptureRequest.CONTROL_MODE, CaptureRequest.CONTROL_MODE_AUTO)
        if (afModes.contains(CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)) {
            builder.set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
        } else if (afModes.contains(CaptureRequest.CONTROL_AF_MODE_AUTO)) {
            builder.set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_AUTO)
        }
        builder.set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
        if (hasFlash) {
            builder.set(
                CaptureRequest.FLASH_MODE,
                if (torchOn) CaptureRequest.FLASH_MODE_TORCH else CaptureRequest.FLASH_MODE_OFF,
            )
        }
    }

    private fun selectCameraId(manager: CameraManager): String? {
        return try {
            val ids = manager.cameraIdList
            ids.firstOrNull { id ->
                manager.getCameraCharacteristics(id).get(CameraCharacteristics.LENS_FACING) ==
                    CameraCharacteristics.LENS_FACING_BACK
            } ?: ids.firstOrNull()
        } catch (_: CameraAccessException) {
            null
        }
    }

    private fun selectFlashCameraId(manager: CameraManager): String? {
        return try {
            manager.cameraIdList.firstOrNull { id ->
                val ch = manager.getCameraCharacteristics(id)
                ch.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
            }
        } catch (_: CameraAccessException) {
            null
        }
    }

    private fun computeQuarterTurns(act: Activity, sensorOrientation: Int, lensFacing: Int): Int {
        val rot = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            act.display?.rotation ?: Surface.ROTATION_0
        } else {
            @Suppress("DEPRECATION")
            act.windowManager.defaultDisplay.rotation
        }
        val displayDegrees = when (rot) {
            Surface.ROTATION_90 -> 90
            Surface.ROTATION_180 -> 180
            Surface.ROTATION_270 -> 270
            else -> 0
        }
        val clockwise = if (lensFacing == CameraCharacteristics.LENS_FACING_FRONT) {
            (sensorOrientation + displayDegrees) % 360
        } else {
            (sensorOrientation - displayDegrees + 360) % 360
        }
        return (clockwise / 90) % 4
    }

    private fun chooseSize(sizes: Array<Size>?, maxW: Int, maxH: Int, fallback: Size): Size {
        if (sizes == null || sizes.isEmpty()) return fallback
        val bounded = sizes.filter { it.width <= maxW && it.height <= maxH && it.width >= 480 && it.height >= 360 }
        if (bounded.isNotEmpty()) {
            return bounded.maxByOrNull { it.width * it.height } ?: fallback
        }
        return sizes.minByOrNull { it.width * it.height } ?: fallback
    }

    private fun extractYPlane(image: android.media.Image): ByteArray? {
        val w = image.width
        val h = image.height
        if (w <= 0 || h <= 0 || image.planes.isEmpty()) return null
        val plane = image.planes[0]
        val buf = plane.buffer
        val rowStride = plane.rowStride
        val pixelStride = plane.pixelStride
        val out = ByteArray(w * h)
        buf.rewind()
        if (pixelStride == 1 && rowStride == w) {
            if (buf.remaining() < out.size) return null
            buf.get(out, 0, out.size)
            return out
        }
        if (pixelStride == 1) {
            for (row in 0 until h) {
                val pos = row * rowStride
                if (pos + w > buf.limit()) return null
                buf.position(pos)
                buf.get(out, row * w, w)
            }
            return out
        }
        val rowBytes = ByteArray(rowStride)
        for (row in 0 until h) {
            val pos = row * rowStride
            if (pos >= buf.limit()) return null
            buf.position(pos)
            val toRead = minOf(rowStride, buf.remaining())
            buf.get(rowBytes, 0, toRead)
            val base = row * w
            for (col in 0 until w) {
                val idx = col * pixelStride
                if (idx >= toRead) return null
                out[base + col] = rowBytes[idx]
            }
        }
        return out
    }

    private fun pickImage(act: Activity, result: MethodChannel.Result) {
        if (pendingPickResult != null) {
            result.error("busy", "正在选择图片", null)
            return
        }
        pendingPickResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "image/*"
        }
        try {
            act.startActivityForResult(intent, REQ_PICK)
        } catch (t: Throwable) {
            pendingPickResult = null
            result.error("unsupported", "当前设备不支持选择图片", null)
        }
    }

    private fun capturePhoto(act: Activity, result: MethodChannel.Result) {
        if (pendingCaptureResult != null) {
            result.error("busy", "正在拍照", null)
            return
        }
        val hasCamera = act.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)
        if (!hasCamera) {
            result.error("noCamera", "未检测到摄像头", null)
            return
        }
        pendingCaptureResult = result
        if (act.checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            pendingPermissionGranted = { doCapture(act, result) }
            pendingPermissionDenied = {
                pendingCaptureResult = null
                result.error("permissionDenied", "未授予相机权限", null)
            }
            act.requestPermissions(arrayOf(Manifest.permission.CAMERA), REQ_CAMERA_PERMISSION)
            return
        }
        doCapture(act, result)
    }

    private fun doCapture(act: Activity, result: MethodChannel.Result) {
        try {
            val dir = File(act.cacheDir, "qr_capture")
            dir.mkdirs()
            // 清理超过 1 小时的遗留拍照临时文件。
            val cutoff = System.currentTimeMillis() - 3600_000L
            dir.listFiles()?.forEach { old ->
                if (old.isFile && old.lastModified() < cutoff) old.delete()
            }
            val file = File.createTempFile("capture_", ".jpg", dir)
            pendingPhotoFile = file
            val uri = FileProvider.getUriForFile(act, act.packageName + ".fileprovider", file)
            val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                putExtra(MediaStore.EXTRA_OUTPUT, uri)
                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                clipData = android.content.ClipData.newUri(act.contentResolver, "qr_capture", uri)
            }
            act.startActivityForResult(intent, REQ_CAPTURE)
        } catch (t: Throwable) {
            pendingCaptureResult = null
            pendingPhotoFile?.delete()
            pendingPhotoFile = null
            result.error("noCamera", "无法打开相机", null)
        }
    }

    private fun deliverUri(uri: Uri, result: MethodChannel.Result) {
        val act = activity
        if (act == null) {
            result.error("unreadable", "无法读取图片", null)
            return
        }
        Thread {
            try {
                var name = "image.jpg"
                var mime = act.contentResolver.getType(uri) ?: guessMime(name)
                try {
                    act.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                        if (c.moveToFirst()) {
                            val n = c.getString(0)
                            if (!n.isNullOrEmpty()) name = n
                        }
                    }
                } catch (_: Throwable) {
                }
                if (mime == "application/octet-stream") mime = guessMime(name)
                val bytes = act.contentResolver.openInputStream(uri)?.use { input ->
                    readLimited(input)
                }
                if (bytes == null || bytes.isEmpty()) {
                    postError(result, "unreadable", "无法读取图片")
                    return@Thread
                }
                postSuccess(result, mapOf("bytes" to bytes, "name" to name, "mime" to mime))
            } catch (t: Throwable) {
                postError(result, "unreadable", "无法读取图片")
            }
        }.start()
    }

    private fun replyFile(file: File, name: String, mime: String, result: MethodChannel.Result, cleanup: () -> Unit) {
        Thread {
            try {
                val bytes = file.inputStream().use { readLimited(it) }
                if (bytes == null || bytes.isEmpty()) {
                    postError(result, "unreadable", "无法读取拍摄结果")
                } else {
                    postSuccess(result, mapOf("bytes" to bytes, "name" to name, "mime" to mime))
                }
            } catch (t: Throwable) {
                postError(result, "unreadable", "无法读取拍摄结果")
            } finally {
                cleanup()
            }
        }.start()
    }

    private fun readLimited(input: java.io.InputStream): ByteArray? {
        val out = java.io.ByteArrayOutputStream()
        val buf = ByteArray(16 * 1024)
        var total = 0
        while (true) {
            val n = input.read(buf)
            if (n < 0) break
            total += n
            if (total > MAX_BYTES) throw IllegalStateException("image too large")
            out.write(buf, 0, n)
        }
        return out.toByteArray()
    }

    private fun guessMime(name: String): String {
        val n = name.lowercase()
        return when {
            n.endsWith(".png") -> "image/png"
            n.endsWith(".webp") -> "image/webp"
            n.endsWith(".gif") -> "image/gif"
            n.endsWith(".bmp") -> "image/bmp"
            n.endsWith(".tif") || n.endsWith(".tiff") -> "image/tiff"
            else -> "image/jpeg"
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())

    private fun postSuccess(result: MethodChannel.Result, value: Any?) {
        mainHandler.post { result.success(value) }
    }

    private fun postError(result: MethodChannel.Result, code: String, message: String) {
        mainHandler.post { result.error(code, message, null) }
    }
}
