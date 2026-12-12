package com.example.flora

import android.content.ActivityNotFoundException
import android.content.ContentUris
import android.content.ContentValues
import android.content.Intent
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.ParcelFileDescriptor
import android.util.Log
import android.view.Choreographer
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.view.ViewGroup
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.Shader
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.view.MotionEvent
import android.view.PixelCopy
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.annotation.RequiresApi
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.inset
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.google.ar.core.Anchor
import com.google.ar.core.CameraConfig
import com.google.ar.core.CameraConfigFilter
import com.google.ar.core.Config
import com.google.ar.core.Frame
import com.google.ar.core.HitResult
import com.google.ar.core.Plane
import com.google.ar.core.Pose
import com.google.ar.core.Session
import com.google.ar.core.TrackingFailureReason
import com.google.ar.core.TrackingState
import com.google.ar.core.exceptions.UnavailableApkTooOldException
import com.google.ar.core.exceptions.UnavailableArcoreNotInstalledException
import com.google.ar.core.exceptions.UnavailableDeviceNotCompatibleException
import com.google.ar.core.exceptions.UnavailableUserDeclinedInstallationException
import io.github.sceneview.SurfaceType
import io.github.sceneview.ar.ARSceneView
import io.github.sceneview.ar.node.AnchorNode as ArAnchorNode
import io.github.sceneview.math.Position
import io.github.sceneview.math.Rotation
import io.github.sceneview.math.Scale
import io.github.sceneview.math.Size
import io.github.sceneview.node.Node as SceneNode
import io.github.sceneview.rememberEngine
import io.github.sceneview.rememberMaterialLoader
import io.github.sceneview.rememberModelInstance
import io.github.sceneview.rememberModelLoader
import io.github.sceneview.rememberOnGestureListener
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.io.File
import java.util.EnumSet
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.hypot
import kotlin.math.roundToInt

/**
 * Flora's own AR camera.
 *
 * A native screen rather than a Flutter one: AR runs on ARCore through
 * SceneView (the maintained successor to Google's Sceneform), and keeping
 * the camera view native is what makes moving, turning and resizing the
 * plant smooth — inside a Flutter page every touch had to pass through
 * Flutter first. Neither the Google app nor Chrome is involved.
 *
 * Opened from Dart over the `flora/ar` channel (see [MainActivity]).
 * Finishes with [RESULT_OPEN_CHROME] when the user asks for Chrome's AR
 * instead, so Dart can open it.
 */
class ArActivity : ComponentActivity() {

    companion object {
        const val EXTRA_MODEL_PATH = "modelPath"
        const val EXTRA_NAME = "name"
        const val RESULT_OPEN_CHROME = 2
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        val modelPath = intent.getStringExtra(EXTRA_MODEL_PATH)
        if (modelPath == null) {
            finish()
            return
        }
        val name = intent.getStringExtra(EXTRA_NAME) ?: ""
        // SceneView reads a local file only as a file:// URI; a bare path
        // is taken for an APK asset and fails to load.
        val modelUri = Uri.fromFile(File(modelPath)).toString()

        setContent {
            FloraArScreen(
                modelUri = modelUri,
                name = name,
                onClose = { finish() },
                onOpenChrome = {
                    setResult(RESULT_OPEN_CHROME)
                    finish()
                },
                onOpenPlayStore = { openArServicesInPlayStore() },
                onCapture = { done ->
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        capturePhoto(done)
                    } else {
                        toast("Saving photos needs Android 10 or newer — take a screenshot instead.")
                        done()
                    }
                },
                onStartVideo = { startVideo() },
                onStopVideo = { stopVideo() },
                lastCapture = lastCapture.value,
                onOpenGallery = { openGallery() },
                onCameraFps = { cameraFps = it },
            )
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) loadLatestCapture()
    }

    /** The newest photo or video Flora saved — what the gallery button shows. */
    private val lastCapture = mutableStateOf<Capture?>(null)

    /** Opens the last capture in the phone's own gallery or player. */
    private fun openGallery() {
        val capture = lastCapture.value
        if (capture == null) {
            toast("No photos or videos yet — tap the white button to take one")
            return
        }
        val view = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(capture.uri, capture.mime)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        try {
            startActivity(view)
        } catch (e: ActivityNotFoundException) {
            toast("No app found to open it")
        }
    }

    /**
     * Finds the newest photo or video Flora saved before, so the gallery
     * button shows it even before anything is captured this time.
     */
    @RequiresApi(Build.VERSION_CODES.Q)
    private fun loadLatestCapture() {
        Thread {
            val latest = listOfNotNull(
                newestIn(
                    MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                    Environment.DIRECTORY_PICTURES + "/Flora/",
                    "image/jpeg",
                ),
                newestIn(
                    MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
                    Environment.DIRECTORY_MOVIES + "/Flora/",
                    "video/mp4",
                ),
            ).maxByOrNull { it.second }?.first ?: return@Thread
            val thumb = runCatching {
                contentResolver.loadThumbnail(latest.uri, android.util.Size(192, 192), null)
            }.getOrNull()
            runOnUiThread {
                // A capture taken meanwhile is newer; keep that one.
                if (lastCapture.value == null) lastCapture.value = latest.copy(thumb = thumb)
            }
        }.start()
    }

    /** The newest item in [relativePath], with when it was added. */
    @RequiresApi(Build.VERSION_CODES.Q)
    private fun newestIn(collection: Uri, relativePath: String, mime: String): Pair<Capture, Long>? =
        runCatching {
            contentResolver.query(
                collection,
                arrayOf(MediaStore.MediaColumns._ID, MediaStore.MediaColumns.DATE_ADDED),
                "${MediaStore.MediaColumns.RELATIVE_PATH} = ?",
                arrayOf(relativePath),
                "${MediaStore.MediaColumns.DATE_ADDED} DESC",
            )?.use { cursor ->
                if (!cursor.moveToFirst()) return@use null
                val uri = ContentUris.withAppendedId(collection, cursor.getLong(0))
                Capture(uri, mime, null) to cursor.getLong(1)
            }
        }.getOrNull()

    /** Set while a video is being recorded (Android 10+ only). */
    private var recorder: Any? = null

    /**
     * How many new pictures a second the AR camera delivers: 60 on phones
     * whose ARCore support includes it (see [chooseCameraConfig]), otherwise
     * 30. Videos are recorded at the same rate — recording faster than the
     * camera would only repeat each picture.
     */
    @Volatile private var cameraFps = 30

    private fun startVideo(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            toast("Recording video needs Android 10 or newer — use your phone's screen recorder.")
            return false
        }
        val source = findTextureView(window.decorView)
        val newRecorder = source?.let { ArVideoRecorder(this, it, cameraFps) }
        if (newRecorder == null || !newRecorder.start()) {
            toast("Couldn't start recording")
            return false
        }
        recorder = newRecorder
        return true
    }

    private fun stopVideo() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return
        val active = recorder as? ArVideoRecorder ?: return
        recorder = null
        val saved = active.stop()
        if (saved != null) {
            lastCapture.value = Capture(saved, "video/mp4", active.thumbnail)
            toast("Video saved to Gallery › Movies › Flora")
        } else {
            toast("Couldn't save the video")
        }
    }

    override fun onPause() {
        // Leaving the screen mid-recording saves what was recorded so far.
        stopVideo()
        super.onPause()
    }

    /**
     * Saves what is on screen — camera picture and plant together — to
     * Gallery › Pictures › Flora. The window copy includes the AR view
     * because it renders into a TextureView (see [FloraArScreen]); the
     * buttons are hidden by the caller first.
     */
    @RequiresApi(Build.VERSION_CODES.Q)
    private fun capturePhoto(done: () -> Unit) {
        val view = window.decorView
        if (view.width == 0 || view.height == 0) {
            done()
            return
        }
        val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        PixelCopy.request(window, bitmap, { result ->
            val saved = if (result == PixelCopy.SUCCESS) saveToGallery(bitmap) else null
            if (saved != null) {
                lastCapture.value = Capture(saved, "image/jpeg", thumbnailOf(bitmap))
                toast("Photo saved to Gallery › Pictures › Flora")
            } else {
                toast("Couldn't save the photo")
            }
            done()
        }, Handler(Looper.getMainLooper()))
    }

    /** Saves [bitmap] as a JPEG; the saved photo's address, or null. */
    @RequiresApi(Build.VERSION_CODES.Q)
    private fun saveToGallery(bitmap: Bitmap): Uri? = runCatching {
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, "Flora_AR_${System.currentTimeMillis()}.jpg")
            put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
            put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/Flora")
            put(MediaStore.Images.Media.IS_PENDING, 1)
        }
        val uri = contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
            ?: return@runCatching null
        val written = contentResolver.openOutputStream(uri)?.use { out ->
            bitmap.compress(Bitmap.CompressFormat.JPEG, 92, out)
        } ?: false
        if (!written) {
            contentResolver.delete(uri, null, null)
            return@runCatching null
        }
        values.clear()
        values.put(MediaStore.Images.Media.IS_PENDING, 0)
        contentResolver.update(uri, values, null, null)
        uri
    }.getOrNull()

    private fun toast(text: String) {
        Toast.makeText(this, text, Toast.LENGTH_SHORT).show()
    }

    /**
     * Google Play Services for AR's page in the Play Store. Coming back from
     * it resumes this screen, and SceneView tries to start AR again — so
     * once it is installed, AR simply starts.
     */
    private fun openArServicesInPlayStore() {
        val store = Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=$AR_SERVICES"))
            .setPackage("com.android.vending")
        val web = Intent(
            Intent.ACTION_VIEW,
            Uri.parse("https://play.google.com/store/apps/details?id=$AR_SERVICES"),
        )
        try {
            startActivity(store)
        } catch (e: ActivityNotFoundException) {
            try {
                startActivity(web)
            } catch (noBrowser: ActivityNotFoundException) {
                toast("Couldn't open the Play Store on this phone.")
            }
        }
    }
}

// ─────────────────────────────── Screen ──────────────────────────────────

/** A photo or video Flora saved, for the gallery button. */
private data class Capture(val uri: Uri, val mime: String, val thumb: Bitmap?)

/** A small copy for the gallery button. */
private fun thumbnailOf(bitmap: Bitmap): Bitmap? = runCatching {
    val width = 192
    val height = (width * bitmap.height / bitmap.width.toFloat()).roundToInt().coerceAtLeast(1)
    Bitmap.createScaledBitmap(bitmap, width, height, true)
}.getOrNull()

private enum class Stage { Searching, Ready, Placed }

/** Google Play Services for AR (ARCore) — the Play Store package. */
private const val AR_SERVICES = "com.google.ar.core"

/** Why AR couldn't start, for the right words and the right way out. */
private enum class ArFailure {
    /** Google Play Services for AR is missing, too old, or its install was declined. */
    NeedsArServices,

    /** Google doesn't support AR on this phone model at all. */
    PhoneUnsupported,

    /** Anything else, e.g. another app holding the camera. */
    Other,
}

private fun failureOf(e: Exception): ArFailure = when (e) {
    is UnavailableArcoreNotInstalledException,
    is UnavailableApkTooOldException,
    is UnavailableUserDeclinedInstallationException -> ArFailure.NeedsArServices
    is UnavailableDeviceNotCompatibleException -> ArFailure.PhoneUnsupported
    else -> ArFailure.Other
}

/** Largest side of the placed plant, in metres. Pinch scales 0.25x–4x. */
private const val PLACED_SIZE = 0.45f
private val SCALE_RANGE = 0.25f..4f

/** Longest video the shutter records in one hold. */
/**
 * How long, after coming back to AR, ARCore gets to recognise the room and
 * bring the placed plant back before the app starts over. Found sooner, it
 * ends sooner — see the relocation check in onSessionUpdated.
 */
private const val RELOCATE_PATIENCE_MS = 8_000L

private const val MAX_VIDEO_SECONDS = 60

private val Glass = Color(0x73000000)
/** Same as the 3D viewer's glass buttons, rgba(0,0,0,0.32). */
private val GlassButton = Color(0x52000000)
private val FloraGreen = Color(0xFF15803D)
private val RecordRed = Color(0xFFDC2626)
private val Ink = Color(0xFF111827)
private val Body = Color(0xFF4B5563)
private val Muted = Color(0xFF6B7280)

/** Holds the latest AR frame without recomposing on every frame. */
private class FrameRef {
    var frame: Frame? = null
    var session: Session? = null

    /** The AR view's size in pixels, for the centre-of-screen floor check. */
    var viewWidth = 0
    var viewHeight = 0

    /** When the floor check last ran, and last saw floor under the centre (ns). */
    var lastFloorCheckNs = 0L
    var lastFloorSeenNs = 0L
}

/**
 * How often the centre-of-screen floor check runs: 10 times a second, the
 * same rate SceneView uses to decide where to draw the white dots.
 */
private const val FLOOR_CHECK_INTERVAL_NS = 100_000_000L

/**
 * How long the dots may be gone before "Tap the white dots" goes back to "Point
 * your camera at the floor" — enough to ride out the dots flickering at a
 * patch's edge, short enough that the words never outlive the dots.
 */
private const val FLOOR_LOST_GRACE_NS = 700_000_000L

/**
 * The placed plant's nodes, for the screen-wide gestures: the anchor that
 * moves it and the pivot that turns and resizes it (see below).
 */
private class PlacedRefs {
    var anchor: ArAnchorNode? = null
    var pivot: SceneNode? = null

    /** The pivot's turn and size, kept here rather than read back. */
    var yaw = 0f
    var scale = 1f

    /** The AR session has been paused (app left) since it started. */
    var wasPaused = false
}

@Composable
private fun FloraArScreen(
    modelUri: String,
    name: String,
    onClose: () -> Unit,
    onOpenChrome: () -> Unit,
    onOpenPlayStore: () -> Unit,
    onCapture: (done: () -> Unit) -> Unit,
    onStartVideo: () -> Boolean,
    onStopVideo: () -> Unit,
    lastCapture: Capture?,
    onOpenGallery: () -> Unit,
    onCameraFps: (Int) -> Unit,
) {
    val engine = rememberEngine()
    val modelLoader = rememberModelLoader(engine)
    val materialLoader = rememberMaterialLoader(engine)
    val scope = rememberCoroutineScope()

    val latest = remember { FrameRef() }
    val placedRefs = remember { PlacedRefs() }
    val density = androidx.compose.ui.platform.LocalDensity.current.density
    val gestures = remember(density) { PlantGestures(latest, placedRefs, density) }
    val contactShadow = remember { contactShadowBitmap() }
    var stage by remember { mutableStateOf(Stage.Searching) }
    var anchor by remember { mutableStateOf<Anchor?>(null) }
    var trackingHint by remember { mutableStateOf<String?>(null) }
    var sessionFailed by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf(ArFailure.Other) }
    var showTrouble by remember { mutableStateOf(false) }
    var tipsVisible by remember { mutableStateOf(false) }
    var hideUi by remember { mutableStateOf(false) }
    var recording by remember { mutableStateOf(false) }
    var recordedSeconds by remember { mutableStateOf(0) }
    var recordProgress by remember { mutableStateOf(0f) }
    var showHowTo by remember { mutableStateOf(false) }

    // Recording clock: fills the shutter's ring every frame and stops the
    // video by itself at the limit.
    LaunchedEffect(recording) {
        recordProgress = 0f
        recordedSeconds = 0
        if (!recording) return@LaunchedEffect
        val start = withFrameMillis { it }
        while (recording) {
            val elapsed = withFrameMillis { it } - start
            recordProgress = (elapsed / (MAX_VIDEO_SECONDS * 1000f)).coerceAtMost(1f)
            recordedSeconds = (elapsed / 1000).toInt()
            if (elapsed >= MAX_VIDEO_SECONDS * 1000L) {
                recording = false
                onStopVideo()
            }
        }
    }

    /** Bumped each time the floor has to be found again. */
    var searchRound by remember { mutableStateOf(0) }

    fun removePlant() {
        // Moving the plant gives it a new anchor each time (see
        // PlantGestures.endMove), so the one it stands on now is released
        // too — not only the first. Before, that one was never released and
        // ARCore kept tracking it for the rest of the session.
        runCatching { placedRefs.anchor?.anchor?.detach() }
        runCatching { anchor?.detach() }
        placedRefs.anchor = null
        placedRefs.pivot = null
        anchor = null
        tipsVisible = false
    }

    val placeAgain = {
        removePlant()
        // The floor check below moves this on to Ready as soon as the dots
        // are under the centre of the screen again — usually at once.
        stage = Stage.Searching
    }

    // Back from the gallery, the recent apps or any pause. ARCore usually
    // finds its place again within a few seconds when the phone points at
    // the same spot, and the plant comes back with it. If it hasn't by
    // then, start over from finding the floor — dots, guide and all —
    // rather than leaving a "placed" screen with nothing on it.
    //
    // Watched on every frame (see onSessionUpdated): the moment the plant's
    // anchor is tracking again, relocating ends and the plant stays. It
    // used to be one look at exactly 5 seconds, and a plant that was back
    // on screen could still be thrown away if tracking happened to blink at
    // that instant — the plant vanished and "Tap the floor" popped up.
    var relocating by remember { mutableStateOf(false) }
    var resumeRound by remember { mutableStateOf(0) }
    val onResumedAfterPause = {
        // The activity already saved any video when it paused.
        recording = false
        showTrouble = false
        if (stage == Stage.Placed) {
            relocating = true
            resumeRound++
        } else {
            stage = Stage.Searching
            searchRound++
        }
    }
    fun giveUpRelocating() {
        relocating = false
        removePlant()
        stage = Stage.Searching
        searchRound++
    }
    LaunchedEffect(resumeRound) {
        if (resumeRound == 0) return@LaunchedEffect
        delay(RELOCATE_PATIENCE_MS)
        // Still not found after all that time: start over.
        if (relocating) giveUpRelocating()
    }

    // No surface after a while: offer Chrome's AR, so a phone that
    // struggles here still has a way into AR.
    LaunchedEffect(searchRound) {
        delay(15_000)
        if (stage == Stage.Searching) showTrouble = true
    }

    // Camera focus. ARCore's own default on most phones is fixed focus,
    // which Google says is "generally better for tracking", but SceneView
    // switches every session to auto focus when it resumes. While Flora is
    // still looking for the floor, auto focus hunting over a plain floor
    // makes the picture breathe in and out and slows the search down, so
    // focus stays fixed until the plant is placed. Then it goes back to
    // auto, so photos, videos and close looks at the leaves are sharp.
    fun applyFocus(session: Session?) {
        session ?: return
        val mode = if (stage == Stage.Placed) Config.FocusMode.AUTO else Config.FocusMode.FIXED
        runCatching {
            val config = session.config
            if (config.focusMode != mode) {
                config.focusMode = mode
                session.configure(config)
            }
        }.onFailure { Log.w("FloraAR", "focus mode $mode not applied", it) }
    }
    LaunchedEffect(stage == Stage.Placed) { applyFocus(latest.session) }
    LaunchedEffect(tipsVisible) {
        if (tipsVisible) {
            delay(6_000)
            tipsVisible = false
        }
    }

    Box(Modifier.fillMaxSize().background(Color.Black)) {
        ARSceneView(
            modifier = Modifier
                .fillMaxSize()
                .onSizeChanged {
                    latest.viewWidth = it.width
                    latest.viewHeight = it.height
                },
            // TextureView rather than SurfaceView, so the photo button's
            // window copy includes the camera picture and the plant.
            surfaceType = SurfaceType.TextureSurface,
            engine = engine,
            modelLoader = modelLoader,
            materialLoader = materialLoader,
            // The dots only show where the plant can go; gone once placed.
            planeRenderer = stage != Stage.Placed,
            // 60 camera pictures a second where the phone supports it in AR,
            // instead of ARCore's default 30 — smoother AR on screen, and the
            // only way a recording can be smooth too. Other phones keep 30.
            sessionCameraConfig = { session ->
                chooseCameraConfig(session).also { chosen ->
                    onCameraFps(runCatching { chosen.fpsRange.upper }.getOrDefault(30))
                }
            },
            // Studio lighting rather than ARCore's estimate of the room's
            // light. The estimate made the plant dark and oddly shiny
            // indoors; this keeps it looking like Blender's material
            // preview and Flora's own 3D viewer, in any room.
            sessionConfiguration = { _, config ->
                config.lightEstimationMode = Config.LightEstimationMode.DISABLED
            },
            onSessionUpdated = { session, frame ->
                latest.frame = frame
                latest.session = session
                if (relocating) {
                    when (placedRefs.anchor?.anchor?.trackingState) {
                        // Back where it was — keep it.
                        TrackingState.TRACKING -> relocating = false
                        // ARCore has given this anchor up for good; waiting
                        // longer can't bring it back.
                        TrackingState.STOPPED -> giveUpRelocating()
                        else -> Unit
                    }
                }
                // "Tap the white dots" exactly while they show. SceneView
                // draws them only on the floor patch under the centre of the
                // screen, so the same centre check decides here. It used to
                // be "ARCore has found a floor patch anywhere", which put the
                // words up while the patch was off to one side and no dots
                // were on screen at all.
                if (anchor == null && stage != Stage.Placed) {
                    val now = frame.timestamp
                    if (now - latest.lastFloorCheckNs >= FLOOR_CHECK_INTERVAL_NS) {
                        latest.lastFloorCheckNs = now
                        if (floorUnderCentre(frame, latest.viewWidth, latest.viewHeight)) {
                            latest.lastFloorSeenNs = now
                            if (stage == Stage.Searching) {
                                stage = Stage.Ready
                                showTrouble = false
                            }
                        } else if (stage == Stage.Ready &&
                            now - latest.lastFloorSeenNs > FLOOR_LOST_GRACE_NS
                        ) {
                            stage = Stage.Searching
                        }
                    }
                }
            },
            onSessionFailed = { e ->
                Log.w("FloraAR", "AR session failed", e)
                failure = failureOf(e)
                sessionFailed = true
            },
            // SceneView tries again each time this screen comes back — e.g.
            // from the Play Store after installing Google Play Services for
            // AR — so a session that starts now clears the earlier failure.
            onSessionCreated = { sessionFailed = false },
            onSessionPaused = { placedRefs.wasPaused = true },
            onSessionResumed = { session ->
                sessionFailed = false
                // Runs right after SceneView has switched to auto focus.
                applyFocus(session)
                if (placedRefs.wasPaused) {
                    placedRefs.wasPaused = false
                    onResumedAfterPause()
                }
            },
            // Once the plant is placed, every touch is Flora's own (see
            // PlantGestures): a finger on the plant moves it, a finger
            // anywhere else turns it, two fingers resize it. Before
            // that, touches go to SceneView, which turns a tap into the
            // placement below.
            onTouchEvent = { e, hit ->
                if (anchor == null) {
                    false
                } else {
                    gestures.onTouch(e, onPlant = hit?.node != null)
                    true
                }
            },
            onTrackingFailureChanged = { reason -> trackingHint = hintFor(reason) },
            onGestureListener = rememberOnGestureListener(
                onSingleTapConfirmed = { e, node ->
                    // A tap on the plant itself is the start of an edit.
                    if (node == null && anchor == null) {
                        val frame = latest.frame
                            ?.takeIf { it.camera.trackingState == TrackingState.TRACKING }
                        val hit = frame
                            ?.let { runCatching { it.hitTest(e) }.getOrNull() }
                            ?.firstOrNull { isPlaneHit(it) }
                        val placed = hit?.let { runCatching { it.createAnchor() }.getOrNull() }
                        if (placed != null) {
                            anchor = placed
                            stage = Stage.Placed
                            showTrouble = false
                            tipsVisible = true
                        }
                    }
                },
            ),
        ) {
            anchor?.let { placedAnchor ->
                // Three nested nodes, as in SceneView's own tap-to-place:
                // the anchor follows a one-finger drag across surfaces, the
                // pivot turns and resizes around the contact point, and
                // the model stands bottom-centred on that point.
                AnchorNode(
                    anchor = placedAnchor,
                    apply = {
                        placedRefs.anchor = this
                        // Moving is done by PlantGestures, not SceneView.
                        isPositionEditable = false
                    },
                ) {
                    Node(
                        // Not editable by SceneView: PlantGestures turns and
                        // resizes it.
                        isEditable = false,
                        apply = {
                            placedRefs.pivot = this
                            placedRefs.yaw = 0f
                            placedRefs.scale = 1f
                        },
                    ) {
                        val instance = rememberModelInstance(modelLoader, fileLocation = modelUri)
                        if (instance != null) {
                            val offset = remember(instance) {
                                val box = instance.asset.boundingBox
                                bottomCenterOffset(box.center, box.halfExtent, PLACED_SIZE)
                            }
                            ModelNode(
                                modelInstance = instance,
                                scaleToUnits = PLACED_SIZE,
                                position = Position(offset[0], offset[1], offset[2]),
                            )
                        }
                        if (instance != null) {
                            // A soft contact shadow under the pot, like the
                            // one Google's and Chrome's AR draw. A light-cast
                            // shadow barely showed on real floors; this one
                            // is always there and turns and scales with the
                            // plant.
                            val footprint = remember(instance) {
                                val box = instance.asset.boundingBox
                                val maxExtent = maxOf(
                                    box.halfExtent[0], box.halfExtent[1], box.halfExtent[2],
                                ) * 2f
                                val scale = if (maxExtent > 0f) PLACED_SIZE / maxExtent else 1f
                                maxOf(box.halfExtent[0], box.halfExtent[2]) * 2f * scale * 1.2f
                            }
                            ImageNode(
                                bitmap = contactShadow,
                                size = Size(footprint, footprint),
                                // A hair above the floor so it never fights it.
                                position = Position(0f, 0.003f, 0f),
                                // SceneView builds an image upright, facing the
                                // camera like a poster, whatever normal it is
                                // given. Tipped back 90° it lies flat on the
                                // floor, as a shadow should.
                                rotation = Rotation(x = -90f),
                            )
                        }
                    }
                }
            }
        }

        if (!hideUi) {
            // ── Top bar ────────────────────────────────────────────────────
            Box(
                modifier = Modifier
                    .align(Alignment.TopStart)
                    .fillMaxWidth()
                    .statusBarsPadding()
                    .padding(16.dp),
            ) {
                GlassIconButton(
                    onClick = onClose,
                    modifier = Modifier.align(Alignment.CenterStart),
                ) { BackIcon() }
                // Centred on the screen, clear of both buttons.
                Box(
                    modifier = Modifier
                        .align(Alignment.Center)
                        .padding(horizontal = 52.dp),
                ) { GlassChip(text = name) }
                if (!recording) {
                    GlassIconButton(
                        onClick = { showHowTo = true },
                        modifier = Modifier.align(Alignment.CenterEnd),
                    ) { InfoIcon() }
                }
            }

            if (recording) {
                Box(
                    modifier = Modifier
                        .align(Alignment.TopCenter)
                        .statusBarsPadding()
                        .padding(top = 70.dp)
                        .clip(RoundedCornerShape(999.dp))
                        .background(Color(0xE6DC2626))
                        .padding(horizontal = 12.dp, vertical = 6.dp),
                ) {
                    BasicText(
                        "●  REC  %d:%02d".format(recordedSeconds / 60, recordedSeconds % 60),
                        style = TextStyle(color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.SemiBold),
                    )
                }
            }

            // ── Guide ──────────────────────────────────────────────────────
            Box(Modifier.align(Alignment.Center)) {
                when {
                    sessionFailed -> GuideCard(
                        text = when (failure) {
                            ArFailure.NeedsArServices ->
                                "AR needs Google Play Services for AR, a free app from " +
                                    "Google. Connect to the internet and install or update " +
                                    "it once — after that, AR works offline."
                            ArFailure.PhoneUnsupported ->
                                "This phone doesn't support AR — Google hasn't approved " +
                                    "this model for it, so no app can show AR here. You " +
                                    "can still view $name in 3D."
                            ArFailure.Other ->
                                "AR couldn't start. Close any other app using the " +
                                    "camera and try again."
                        },
                    )
                    relocating -> GuideCard(
                        text = "Point at where $name was and move your phone slowly",
                        icon = { MovingPhone() },
                    )
                    // Both only while no plant is standing in the room, so
                    // neither can ever show over one.
                    // Side to side, not just tilting: ARCore finds the floor
                    // from how it shifts as the phone moves.
                    stage == Stage.Searching && anchor == null -> GuideCard(
                        text = trackingHint
                            ?: "Point your camera at the floor and slowly move your phone side to side",
                        icon = { MovingPhone() },
                    )
                    stage == Stage.Ready && anchor == null -> GuideCard(
                        text = trackingHint ?: "Tap the white dots to place $name",
                        icon = { GlyphIcon("☝") },
                    )
                    trackingHint != null -> GuideCard(text = trackingHint!!)
                }
            }

            // ── Bottom ─────────────────────────────────────────────────────
            Column(
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .navigationBarsPadding()
                    .padding(start = 16.dp, end = 16.dp, bottom = 24.dp)
                    .fillMaxWidth(),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                val tipsAlpha by animateFloatAsState(
                    targetValue = if (tipsVisible) 1f else 0f,
                    animationSpec = tween(500),
                    label = "tips",
                )
                if (tipsAlpha > 0f) {
                    GlassPanel(Modifier.alpha(tipsAlpha)) {
                        PanelText(
                            "Placed! Drag the plant to move it · Slide anywhere else to " +
                                "turn it · Pinch to resize\nTap the white button for a " +
                                "photo · Hold it to record a video",
                        )
                    }
                    Spacer(Modifier.height(12.dp))
                }

                // Chrome's AR runs on the same Google Play Services for AR, so
                // when that is what's missing, or the phone can't do AR at
                // all, Chrome can't help — the way out is the Play Store, or
                // back to the 3D view.
                if (sessionFailed && failure == ArFailure.NeedsArServices) {
                    PillButton(
                        label = "Get it from the Play Store",
                        modifier = Modifier.fillMaxWidth(),
                        onClick = onOpenPlayStore,
                    )
                    Spacer(Modifier.height(12.dp))
                } else if (sessionFailed && failure == ArFailure.PhoneUnsupported) {
                    PillButton(
                        label = "Back to 3D view",
                        modifier = Modifier.fillMaxWidth(),
                        onClick = onClose,
                    )
                    Spacer(Modifier.height(12.dp))
                } else if ((showTrouble || sessionFailed) && stage != Stage.Placed) {
                    if (showTrouble && !sessionFailed) {
                        GlassPanel {
                            // A plain, shiny or dark floor gives ARCore nothing
                            // to lock on to; something lying on it does.
                            PanelText(
                                "Can't find the floor? Turn on more lights, or put " +
                                    "something on the floor — a slipper or a bag — and " +
                                    "point at it.",
                            )
                        }
                        Spacer(Modifier.height(12.dp))
                    }
                    PillButton(
                        label = "Open AR in Chrome instead",
                        modifier = Modifier.fillMaxWidth(),
                        onClick = onOpenChrome,
                    )
                    // Chrome's AR is Google's, not Flora's: on some phones
                    // Chrome downloads its AR part, or an update to Google
                    // Play Services for AR, the first time — which needs a
                    // connection. Said up front rather than discovered.
                    Spacer(Modifier.height(6.dp))
                    BasicText(
                        "On some phones Chrome needs internet the first time.",
                        style = TextStyle(
                            color = Color.White.copy(alpha = 0.8f),
                            fontSize = 12.sp,
                            textAlign = TextAlign.Center,
                        ),
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Spacer(Modifier.height(12.dp))
                }

                // Camera-style bar: shutter in the middle, "place again" on
                // its left and the gallery on its right, where a camera app
                // keeps them.
                Box(Modifier.fillMaxWidth().height(96.dp)) {
                    if (stage == Stage.Placed && !recording) {
                        GlassIconButton(
                            onClick = placeAgain,
                            size = 52.dp,
                            modifier = Modifier.align(Alignment.CenterStart).padding(start = 12.dp),
                        ) { PlaceAgainIcon() }
                    }
                    if (stage == Stage.Placed) {
                        ShutterButton(
                            recording = recording,
                            progress = recordProgress,
                            modifier = Modifier.align(Alignment.Center),
                            onTap = {
                                scope.launch {
                                    // Buttons out of the picture, give the screen
                                    // a frame to redraw without them, then copy it.
                                    hideUi = true
                                    delay(150)
                                    onCapture { hideUi = false }
                                }
                            },
                            onHoldStart = {
                                if (!recording && onStartVideo()) {
                                    recording = true
                                    tipsVisible = false
                                }
                            },
                            onHoldEnd = {
                                if (recording) {
                                    recording = false
                                    onStopVideo()
                                }
                            },
                        )
                    }
                    if (!recording) {
                        GalleryButton(
                            capture = lastCapture,
                            onClick = onOpenGallery,
                            modifier = Modifier.align(Alignment.CenterEnd).padding(end = 12.dp),
                        )
                    }
                }
            }
        }

        if (showHowTo && !hideUi) {
            HowToSheet(name = name, onClose = { showHowTo = false })
        }
    }
}

/**
 * Every touch once the plant is placed:
 *
 * - **One finger on the plant** — moves it across the floor, keeping its
 *   heading. It follows the finger's movement rather than jumping under it.
 * - **One finger anywhere else** — turns it. A straight slide turns it the
 *   way the finger goes; a circle turns it with the circle (clockwise turns
 *   it clockwise, a full circle all the way round).
 * - **Two fingers** — pinch to resize. Only that: see [twoFingers].
 *
 * A slide off the plant is read as straight or circular from how much its
 * direction bends over its first [DECIDE_AFTER_DP]: a thumb sweeping
 * straight bends a little, a drawn circle bends a lot. It turns the plant
 * from the first movement either way.
 */
private class PlantGestures(
    private val latest: FrameRef,
    private val refs: PlacedRefs,
    density: Float,
) {
    private enum class Mode { None, Move, Turn, TwoFingers, Ignore }

    private var mode = Mode.None

    private val decideAfterPx = DECIDE_AFTER_DP * density
    private val minStepPx = 3f * density
    private val degreesPerPx = SLIDE_DEGREES_PER_DP / density

    // One finger turning
    private var lastX = 0f
    private var lastY = 0f
    private var lastHeading: Float? = null
    private var bend = 0f
    private var travel = 0f
    private var circular = false

    // Moving
    private var moveStartHit: FloatArray? = null
    private var moveStartPosition: FloatArray? = null
    private var movePlane: Plane? = null

    // Two fingers
    private var previousSpan = 0f

    /** [onPlant] — the touch began on the plant (or its shadow). */
    fun onTouch(e: MotionEvent, onPlant: Boolean) {
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                lastX = e.x
                lastY = e.y
                lastHeading = null
                bend = 0f
                travel = 0f
                circular = false
                if (onPlant) {
                    mode = Mode.Move
                    beginMove(e.x, e.y)
                } else {
                    mode = Mode.Turn
                }
            }
            MotionEvent.ACTION_POINTER_DOWN -> {
                if (mode == Mode.Move) endMove()
                if (e.pointerCount >= 2) {
                    mode = Mode.TwoFingers
                    previousSpan = span(e)
                }
            }
            MotionEvent.ACTION_MOVE -> when (mode) {
                Mode.Move -> moveTo(e.x, e.y)
                Mode.Turn -> turnStep(e)
                Mode.TwoFingers -> if (e.pointerCount >= 2) twoFingers(e)
                else -> Unit
            }
            // Down to one finger mid-gesture: stop until it lifts, rather
            // than lurching into a move or turn.
            MotionEvent.ACTION_POINTER_UP -> if (mode == Mode.TwoFingers) mode = Mode.Ignore
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                if (mode == Mode.Move) endMove()
                mode = Mode.None
            }
        }
    }

    private fun turnStep(e: MotionEvent) {
        val dx = e.x - lastX
        val dy = e.y - lastY
        val step = hypot(dx, dy)
        if (step < minStepPx) return
        val heading = atan2(dy, dx)
        val turned = lastHeading?.let { wrap(heading - it) } ?: 0f
        lastHeading = heading
        lastX = e.x
        lastY = e.y

        if (!circular && travel < decideAfterPx) {
            bend += turned
            travel += step
            if (abs(bend) >= CIRCLE_BEND_RADIANS) circular = true
        }
        if (circular) {
            turnByScreenAngle(turned)
        } else {
            // Sliding right turns the side facing you to the right.
            turnByDegrees(dx * degreesPerPx)
        }
    }

    /**
     * Two fingers only resize. Turning with them too made every pinch also
     * twist the plant a little, since fingers never pinch in a perfectly
     * straight line; one finger turns it instead.
     */
    private fun twoFingers(e: MotionEvent) {
        val span = span(e)
        if (previousSpan > 0f) scaleBy(span / previousSpan)
        previousSpan = span
    }

    /**
     * Screen angles grow clockwise (y points down); turning about the up
     * axis grows anticlockwise seen from above — hence the minus, so a
     * clockwise finger turns the plant clockwise.
     */
    private fun turnByScreenAngle(screenRadians: Float) {
        turnByDegrees(-Math.toDegrees(screenRadians.toDouble()).toFloat())
    }

    /**
     * Kept as a plain angle, not quaternion maths: kotlin-math's quaternion
     * operators are inline functions compiled for Java 21, which this
     * Java 17 app can't inline. Read back from [PlacedRefs.yaw] rather than
     * from the node, whose Euler angles can come back flipped.
     */
    private fun turnByDegrees(degrees: Float) {
        val pivot = refs.pivot ?: return
        refs.yaw = (refs.yaw + degrees) % 360f
        pivot.rotation = Rotation(y = refs.yaw)
    }

    private fun scaleBy(factor: Float) {
        val pivot = refs.pivot ?: return
        refs.scale = (refs.scale * factor).coerceIn(SCALE_RANGE.start, SCALE_RANGE.endInclusive)
        pivot.scale = Scale(refs.scale)
    }

    private fun beginMove(x: Float, y: Float) {
        val anchorNode = refs.anchor ?: return
        val hit = planeHit(x, y) ?: return
        moveStartHit = hit.hitPose.translation
        moveStartPosition = anchorNode.pose.translation
        movePlane = hit.trackable as? Plane
        // Hold the anchor still while the finger moves it.
        anchorNode.updateAnchorPose = false
    }

    private fun moveTo(x: Float, y: Float) {
        val anchorNode = refs.anchor ?: return
        val hit = planeHit(x, y) ?: return
        val startHit = moveStartHit
        val startPosition = moveStartPosition
        if (startHit == null || startPosition == null) {
            // The first touch missed the floor; start from here instead.
            moveStartHit = hit.hitPose.translation
            moveStartPosition = anchorNode.pose.translation
            movePlane = hit.trackable as? Plane
            anchorNode.updateAnchorPose = false
            return
        }
        val now = hit.hitPose.translation
        anchorNode.pose = Pose(
            floatArrayOf(
                startPosition[0] + now[0] - startHit[0],
                now[1],
                startPosition[2] + now[2] - startHit[2],
            ),
            anchorNode.pose.rotationQuaternion,
        )
        movePlane = hit.trackable as? Plane
    }

    /** Re-anchors the plant where the finger let go. */
    private fun endMove() {
        val anchorNode = refs.anchor
        if (anchorNode != null && moveStartHit != null) {
            val newAnchor = runCatching { movePlane?.createAnchor(anchorNode.pose) }.getOrNull()
            if (newAnchor != null) {
                val old = anchorNode.anchor
                anchorNode.anchor = newAnchor
                runCatching { old.detach() }
            }
            anchorNode.updateAnchorPose = true
        }
        moveStartHit = null
        moveStartPosition = null
        movePlane = null
    }

    private fun planeHit(x: Float, y: Float): HitResult? {
        val frame = latest.frame
            ?.takeIf { it.camera.trackingState == TrackingState.TRACKING }
            ?: return null
        return runCatching { frame.hitTest(x, y) }.getOrNull()?.firstOrNull { isPlaneHit(it) }
    }

    private fun span(e: MotionEvent) = hypot(e.getX(1) - e.getX(0), e.getY(1) - e.getY(0))

    private fun wrap(radians: Float): Float {
        var r = radians
        while (r > PI) r -= (2 * PI).toFloat()
        while (r < -PI) r += (2 * PI).toFloat()
        return r
    }

    companion object {
        /** How far a slide travels before it counts as straight or circular. */
        const val DECIDE_AFTER_DP = 36f

        /** Bend over that distance that makes it a circle (~29°). */
        const val CIRCLE_BEND_RADIANS = 0.5f

        /** Degrees turned per dp of a straight slide (a full width ≈ one turn). */
        const val SLIDE_DEGREES_PER_DP = 0.9f
    }
}

/**
 * A round black shadow, darkest in the middle and fading to nothing.
 *
 * Two zones, like a real plant's shadow under soft room light:
 *  * A dark core where the pot meets the floor — about the inner third,
 *    which is roughly the pot's share of the plant's width. Real contact
 *    shadows are close to black, and this is what makes the plant look
 *    like it is standing on the floor rather than hovering over it.
 *  * A lighter, wider band for the leaves above, fading out to the edge.
 *
 * The first version peaked at 55% and was already down to 30% halfway
 * out, which almost disappeared on bright floors once the camera adjusted
 * its exposure. This one peaks at 82% and stays visible much further out.
 */
private fun contactShadowBitmap(): Bitmap {
    val size = 256
    val half = size / 2f
    val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
    val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = RadialGradient(
            half, half, half,
            intArrayOf(
                0xD1000000.toInt(), // 82% — under the pot
                0xB0000000.toInt(), // 69% — the pot's edge
                0x66000000,         // 40% — under the lower leaves
                0x2B000000,         // 17%
                0x00000000,         // gone at the edge
            ),
            floatArrayOf(0f, 0.32f, 0.56f, 0.8f, 1f),
            Shader.TileMode.CLAMP,
        )
    }
    Canvas(bitmap).drawCircle(half, half, half, paint)
    return bitmap
}

/**
 * The camera mode AR runs in.
 *
 * ARCore runs the camera at 30 pictures a second unless the app asks for
 * more, and only some phones can do 60 while tracking. This takes the
 * sharpest 60 fps mode the phone has, and on a phone with none, the sharpest
 * 30 fps mode — what SceneView chose by itself before this
 * (`highestResolutionCameraConfig`), so those phones see no change at all.
 *
 * 60 uses a little more battery and warmth, as any 60 fps camera does.
 */
private fun chooseCameraConfig(session: Session): CameraConfig {
    fun sharpest(fps: CameraConfig.TargetFps): CameraConfig? = runCatching {
        session.getSupportedCameraConfigs(
            CameraConfigFilter(session).setTargetFps(EnumSet.of(fps)),
        ).maxWithOrNull(
            // The camera picture AR draws first, then the image it tracks with.
            compareBy<CameraConfig> { it.textureSize.width * it.textureSize.height }
                .thenBy { it.imageSize.width * it.imageSize.height },
        )
    }.getOrNull()

    return sharpest(CameraConfig.TargetFps.TARGET_FPS_60)
        ?: sharpest(CameraConfig.TargetFps.TARGET_FPS_30)
        ?: session.cameraConfig
}

private fun hintFor(reason: TrackingFailureReason?): String? = when (reason) {
    TrackingFailureReason.INSUFFICIENT_LIGHT -> "It's too dark here — try a brighter spot"
    TrackingFailureReason.EXCESSIVE_MOTION -> "Moving too fast — move your phone slowly"
    TrackingFailureReason.INSUFFICIENT_FEATURES ->
        "Point at a surface with some texture or pattern"
    TrackingFailureReason.CAMERA_UNAVAILABLE -> "The camera is busy — close other camera apps"
    else -> null
}

/**
 * A hit counts when it lands inside a tracked surface that hasn't been
 * merged into another one. Tap and drag both use it, so the plant can't be
 * pulled off the surface.
 */
private fun isPlaneHit(hit: HitResult): Boolean {
    val plane = hit.trackable as? Plane ?: return false
    // Floors and tabletops only — the surfaces SceneView draws dots on.
    return plane.type == Plane.Type.HORIZONTAL_UPWARD_FACING &&
        plane.trackingState == TrackingState.TRACKING &&
        plane.subsumedBy == null &&
        plane.isPoseInPolygon(hit.hitPose)
}

/**
 * Whether the centre of the screen is on a floor patch ARCore has found —
 * the same test SceneView makes to decide where the white dots go.
 */
private fun floorUnderCentre(frame: Frame, width: Int, height: Int): Boolean {
    if (width <= 0 || height <= 0) return false
    if (frame.camera.trackingState != TrackingState.TRACKING) return false
    return runCatching {
        frame.hitTest(width / 2f, height / 2f).any { isPlaneHit(it) }
    }.getOrDefault(false)
}

/**
 * Offset that stands a model scaled to [size] metres bottom-centred on its
 * parent's origin, wherever the source file put its own origin.
 */
private fun bottomCenterOffset(center: FloatArray, halfExtent: FloatArray, size: Float): FloatArray {
    val maxExtent = maxOf(halfExtent[0], halfExtent[1], halfExtent[2]) * 2f
    val scale = if (maxExtent > 0f) size / maxExtent else 1f
    return floatArrayOf(
        -center[0] * scale,
        (halfExtent[1] - center[1]) * scale,
        -center[2] * scale,
    )
}

// ─────────────────────────────── Pieces ──────────────────────────────────

/** Round frosted button, the same 40 dp glass circle as the 3D viewer's. */
@Composable
private fun GlassIconButton(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    size: Dp = 40.dp,
    icon: @Composable () -> Unit,
) {
    Box(
        modifier = modifier
            .size(size)
            .clip(CircleShape)
            .background(GlassButton)
            .clickable(onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        icon()
    }
}

/** The app's back icon (Material "arrow back iOS new", rounded). */
@Composable
private fun BackIcon() {
    Canvas(Modifier.size(18.dp)) {
        val u = size.width / 24f
        val chevron = Path().apply {
            moveTo(16.5f * u, 3.5f * u)
            lineTo(8f * u, 12f * u)
            lineTo(16.5f * u, 20.5f * u)
        }
        drawPath(
            chevron,
            Color.White,
            style = Stroke(width = 2.6f * u, cap = StrokeCap.Round, join = StrokeJoin.Round),
        )
    }
}

/** Outlined "i" in a circle — opens the how-to sheet. */
@Composable
private fun InfoIcon() {
    Canvas(Modifier.size(20.dp)) {
        val u = size.width / 24f
        drawCircle(Color.White, radius = 9.5f * u, style = Stroke(width = 2f * u))
        drawLine(
            Color.White,
            start = Offset(12f * u, 11f * u),
            end = Offset(12f * u, 17f * u),
            strokeWidth = 2.2f * u,
            cap = StrokeCap.Round,
        )
        drawCircle(Color.White, radius = 1.4f * u, center = Offset(12f * u, 7.6f * u))
    }
}

/** Circular arrow — place the plant again. */
@Composable
private fun PlaceAgainIcon() {
    Canvas(Modifier.size(22.dp)) {
        val u = size.width / 24f
        val line = Stroke(width = 2.2f * u, cap = StrokeCap.Round, join = StrokeJoin.Round)
        inset(3f * u) {
            // Open at the top, from 1 o'clock round to 11 o'clock.
            drawArc(Color.White, startAngle = -60f, sweepAngle = 300f, useCenter = false, style = line)
        }
        // Arrowhead on the 11 o'clock end, pointing on round the circle.
        val head = Path().apply {
            moveTo(3.4f * u, 3.6f * u)
            lineTo(7.5f * u, 4.2f * u)
            lineTo(6.9f * u, 8.3f * u)
        }
        drawPath(head, Color.White, style = line)
    }
}

/**
 * Bottom-right button, as in a camera app: the newest photo or video as a
 * round thumbnail (with a play mark for a video), or a gallery icon when
 * there is none yet.
 */
@Composable
private fun GalleryButton(capture: Capture?, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val thumb = capture?.thumb
    Box(
        modifier = modifier
            .size(52.dp)
            .clip(CircleShape)
            .background(GlassButton)
            .border(2.dp, Color.White, CircleShape)
            .clickable(onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        if (thumb != null) {
            val image = remember(thumb) { thumb.asImageBitmap() }
            Image(
                bitmap = image,
                contentDescription = "Your last photo or video",
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
            )
            if (capture?.mime?.startsWith("video") == true) PlayBadge()
        } else {
            GalleryIcon()
        }
    }
}

/** Picture frame with a hill and a sun. */
@Composable
private fun GalleryIcon() {
    Canvas(Modifier.size(22.dp)) {
        val u = size.width / 24f
        val line = Stroke(width = 2f * u, cap = StrokeCap.Round, join = StrokeJoin.Round)
        inset(3f * u) {
            drawRoundRect(Color.White, cornerRadius = CornerRadius(3f * u, 3f * u), style = line)
        }
        val hills = Path().apply {
            moveTo(6.5f * u, 17f * u)
            lineTo(10f * u, 12.5f * u)
            lineTo(13f * u, 15.5f * u)
            lineTo(15.5f * u, 13f * u)
            lineTo(17.5f * u, 17f * u)
        }
        drawPath(hills, Color.White, style = line)
        drawCircle(Color.White, radius = 1.6f * u, center = Offset(15.5f * u, 8.5f * u))
    }
}

/** Small play mark over a video's thumbnail. */
@Composable
private fun PlayBadge() {
    Canvas(Modifier.size(22.dp)) {
        val u = size.width / 24f
        drawCircle(Color(0x99000000))
        val triangle = Path().apply {
            moveTo(9.5f * u, 7f * u)
            lineTo(17.5f * u, 12f * u)
            lineTo(9.5f * u, 17f * u)
            close()
        }
        drawPath(triangle, Color.White)
    }
}

@Composable
private fun GlassChip(text: String) {
    Box(
        modifier = Modifier
            .clip(RoundedCornerShape(999.dp))
            .background(Glass)
            .padding(horizontal = 14.dp, vertical = 9.dp),
    ) {
        BasicText(
            text,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            style = TextStyle(color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.SemiBold),
        )
    }
}

@Composable
private fun GlassPanel(modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    Box(
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(Glass)
            .padding(horizontal = 16.dp, vertical = 14.dp),
        contentAlignment = Alignment.Center,
    ) {
        content()
    }
}

@Composable
private fun PanelText(text: String) {
    BasicText(
        text,
        style = TextStyle(
            color = Color.White,
            fontSize = 13.sp,
            lineHeight = 20.sp,
            textAlign = TextAlign.Center,
        ),
    )
}

@Composable
private fun GuideCard(text: String, icon: (@Composable () -> Unit)? = null) {
    Column(
        modifier = Modifier
            .widthIn(max = 300.dp)
            .padding(horizontal = 24.dp)
            .clip(RoundedCornerShape(20.dp))
            .background(Glass)
            .padding(horizontal = 20.dp, vertical = 20.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        if (icon != null) {
            icon()
            Spacer(Modifier.height(14.dp))
        }
        BasicText(
            text,
            style = TextStyle(
                color = Color.White,
                fontSize = 15.sp,
                lineHeight = 22.sp,
                textAlign = TextAlign.Center,
            ),
        )
    }
}

@Composable
private fun GlyphIcon(glyph: String) {
    BasicText(glyph, style = TextStyle(color = Color.White, fontSize = 34.sp))
}

/** A phone outline swaying side to side — "move your phone slowly". */
@Composable
private fun MovingPhone() {
    val transition = rememberInfiniteTransition(label = "phone")
    val t by transition.animateFloat(
        initialValue = -1f,
        targetValue = 1f,
        animationSpec = infiniteRepeatable(
            animation = tween(1100, easing = FastOutSlowInEasing),
            repeatMode = RepeatMode.Reverse,
        ),
        label = "sway",
    )
    Box(
        modifier = Modifier
            .graphicsLayer {
                translationX = 18.dp.toPx() * t
                rotationZ = 8f * t
            }
            .size(width = 24.dp, height = 40.dp)
            .border(2.dp, Color.White, RoundedCornerShape(6.dp)),
    )
}

@Composable
private fun PillButton(label: String, modifier: Modifier = Modifier, onClick: () -> Unit) {
    Box(
        modifier = modifier
            .height(52.dp)
            .clip(RoundedCornerShape(999.dp))
            .background(FloraGreen)
            .clickable(onClick = onClick)
            .padding(horizontal = 22.dp),
        contentAlignment = Alignment.Center,
    ) {
        BasicText(
            label,
            style = TextStyle(color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.SemiBold),
        )
    }
}

/**
 * Camera shutter. Tap: photo. Hold: records video until released, like
 * Google's AR — the ring grows, the centre turns into a red stop square and
 * a red arc fills the ring over the 60 seconds a video can last.
 */
@Composable
private fun ShutterButton(
    recording: Boolean,
    progress: Float,
    onTap: () -> Unit,
    onHoldStart: () -> Unit,
    onHoldEnd: () -> Unit,
    modifier: Modifier = Modifier,
) {
    // The gesture handler below is set up once; these keep it calling the
    // latest callbacks.
    val tap by rememberUpdatedState(onTap)
    val holdStart by rememberUpdatedState(onHoldStart)
    val holdEnd by rememberUpdatedState(onHoldEnd)

    Box(
        modifier = modifier
            .size(if (recording) 92.dp else 76.dp)
            .pointerInput(Unit) {
                detectTapGestures(
                    onPress = {
                        tryAwaitRelease()
                        holdEnd()
                    },
                    onLongPress = { holdStart() },
                    onTap = { tap() },
                )
            },
        contentAlignment = Alignment.Center,
    ) {
        Canvas(Modifier.fillMaxSize()) {
            val ring = 5.dp.toPx()
            inset(ring / 2f) {
                drawCircle(
                    Color.White.copy(alpha = if (recording) 0.45f else 1f),
                    style = Stroke(width = ring),
                )
                if (recording) {
                    drawArc(
                        RecordRed,
                        startAngle = -90f,
                        sweepAngle = 360f * progress,
                        useCenter = false,
                        style = Stroke(width = ring, cap = StrokeCap.Round),
                    )
                }
            }
        }
        Box(
            Modifier
                .size(if (recording) 30.dp else 60.dp)
                .clip(if (recording) RoundedCornerShape(8.dp) else CircleShape)
                .background(if (recording) RecordRed else Color.White),
        )
    }
}

/** Full how-to for the AR screen, opened from the ⓘ button. */
@Composable
private fun HowToSheet(name: String, onClose: () -> Unit) {
    val noRipple = remember { MutableInteractionSource() }
    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color(0x99000000))
            .clickable(interactionSource = noRipple, indication = null, onClick = onClose),
        contentAlignment = Alignment.BottomCenter,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp))
                .background(Color.White)
                // Taps on the sheet itself don't close it.
                .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) {}
                .navigationBarsPadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 24.dp, vertical = 22.dp),
        ) {
            BasicText(
                "Using AR",
                style = TextStyle(color = Ink, fontSize = 20.sp, fontWeight = FontWeight.Bold),
            )
            Spacer(Modifier.height(4.dp))
            BasicText(
                "See $name in your own space",
                style = TextStyle(color = Muted, fontSize = 13.sp),
            )
            Spacer(Modifier.height(18.dp))
            HowToRow("Find the floor", "Point your camera at the floor and slowly move your phone side to side. Good light helps.")
            HowToRow("Place", "White dots show where the floor was found. Tap them.")
            HowToRow("Move", "Touch the plant and drag it.")
            HowToRow("Turn", "Slide one finger anywhere else on the screen — straight or in a circle.")
            HowToRow("Resize", "Pinch with two fingers.")
            HowToRow("Photo", "Tap the white button.")
            HowToRow("Video", "Hold the white button. It stops when you let go, or after 60 seconds.")
            HowToRow("Gallery", "Tap the picture at the bottom right to see what you captured.")
            HowToRow("Start over", "Tap the circular arrow to place it again.")
            Spacer(Modifier.height(18.dp))
            PillButton(label = "Got it", modifier = Modifier.fillMaxWidth(), onClick = onClose)
        }
    }
}

@Composable
private fun HowToRow(label: String, text: String) {
    Row(Modifier.fillMaxWidth().padding(vertical = 7.dp)) {
        BasicText(
            label,
            modifier = Modifier.width(104.dp),
            style = TextStyle(color = FloraGreen, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, lineHeight = 20.sp),
        )
        BasicText(
            text,
            modifier = Modifier.weight(1f),
            style = TextStyle(color = Body, fontSize = 14.sp, lineHeight = 20.sp),
        )
    }
}

// ─────────────────────────────── Video ───────────────────────────────────

/**
 * Records the AR view — camera picture and plant, without Flora's buttons —
 * to Gallery › Movies › Flora as an MP4.
 *
 * SceneView offers no way to hand its picture to a video encoder, so this
 * copies the AR view's TextureView onto the encoder's input surface — 60
 * times a second when the AR camera runs at 60, otherwise 30 — and a
 * background thread writes what the encoder produces into the file. Video
 * only, no sound.
 */
@RequiresApi(Build.VERSION_CODES.Q)
private class ArVideoRecorder(
    private val activity: ComponentActivity,
    private val source: TextureView,
    cameraFps: Int,
) {
    /** 60 only when the AR camera itself delivers 60; never more. */
    private val fps = if (cameraFps >= 60) 60 else 30

    /**
     * Time between copied frames, less 4 ms of slack. Screen refreshes don't
     * land exactly on time, and with no slack one arriving a hair early was
     * skipped — at 30 fps that could drop frames it should have kept, so a
     * "30 fps" video played back closer to 20.
     */
    private val frameIntervalNanos = 1_000_000_000L / fps - 4_000_000L

    private var encoder: MediaCodec? = null
    private var inputSurface: Surface? = null
    private var muxer: MediaMuxer? = null
    private var fileDescriptor: ParcelFileDescriptor? = null
    private var uri: Uri? = null
    private var drainThread: Thread? = null
    private var frameBitmap: Bitmap? = null
    private var lastFrameNanos = 0L

    @Volatile private var muxerStarted = false
    @Volatile private var samplesWritten = 0
    private var trackIndex = -1
    private var firstPtsUs = -1L

    var isRecording = false
        private set

    /** A small copy of the first frame, for the gallery button. */
    var thumbnail: Bitmap? = null
        private set

    private val frameCallback = object : Choreographer.FrameCallback {
        override fun doFrame(frameTimeNanos: Long) {
            if (!isRecording) return
            if (frameTimeNanos - lastFrameNanos >= frameIntervalNanos) {
                lastFrameNanos = frameTimeNanos
                drawFrame()
            }
            Choreographer.getInstance().postFrameCallback(this)
        }
    }

    fun start(): Boolean {
        if (source.width == 0 || source.height == 0) return false
        return try {
            val width = VIDEO_WIDTH
            val height = ((source.height.toFloat() / source.width * width) / 16f)
                .roundToInt() * 16

            val values = ContentValues().apply {
                put(MediaStore.Video.Media.DISPLAY_NAME, "Flora_AR_${System.currentTimeMillis()}.mp4")
                put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
                put(MediaStore.Video.Media.RELATIVE_PATH, Environment.DIRECTORY_MOVIES + "/Flora")
                put(MediaStore.Video.Media.IS_PENDING, 1)
            }
            val newUri = activity.contentResolver
                .insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values)
                ?: return false
            uri = newUri
            val fd = activity.contentResolver.openFileDescriptor(newUri, "rw")
                ?: throw IllegalStateException("No file to record into")
            fileDescriptor = fd

            val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
                setInteger(
                    MediaFormat.KEY_COLOR_FORMAT,
                    MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface,
                )
                // Twice the pictures need more data to stay as sharp.
                setInteger(MediaFormat.KEY_BIT_RATE, if (fps == 60) 10_000_000 else 6_000_000)
                setInteger(MediaFormat.KEY_FRAME_RATE, fps)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
            }
            val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            inputSurface = codec.createInputSurface()
            codec.start()
            encoder = codec
            muxer = MediaMuxer(fd.fileDescriptor, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            frameBitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)

            isRecording = true
            lastFrameNanos = 0L
            drainThread = Thread({ drain() }, "flora-ar-video").also { it.start() }
            Choreographer.getInstance().postFrameCallback(frameCallback)
            true
        } catch (e: Exception) {
            Log.e("FloraAR", "Couldn't start recording", e)
            isRecording = false
            cleanUp(keepFile = false)
            false
        }
    }

    /** Stops and saves. The saved video's address, or null if none was. */
    fun stop(): Uri? {
        if (!isRecording) return null
        isRecording = false
        Choreographer.getInstance().removeFrameCallback(frameCallback)
        runCatching { encoder?.signalEndOfInputStream() }
        runCatching { drainThread?.join(3_000) }
        val saved = muxerStarted && samplesWritten > 0
        val savedUri = if (saved) uri else null
        cleanUp(keepFile = saved)
        return savedUri
    }

    private fun drawFrame() {
        val surface = inputSurface ?: return
        val bitmap = frameBitmap ?: return
        runCatching {
            source.getBitmap(bitmap)
            if (thumbnail == null) thumbnail = thumbnailOf(bitmap)
            val canvas = surface.lockHardwareCanvas()
            try {
                canvas.drawBitmap(bitmap, 0f, 0f, null)
            } finally {
                surface.unlockCanvasAndPost(canvas)
            }
        }
    }

    private fun drain() {
        val codec = encoder ?: return
        val mux = muxer ?: return
        val info = MediaCodec.BufferInfo()
        try {
            while (true) {
                val index = codec.dequeueOutputBuffer(info, 10_000)
                if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    trackIndex = mux.addTrack(codec.outputFormat)
                    mux.start()
                    muxerStarted = true
                } else if (index >= 0) {
                    val buffer = codec.getOutputBuffer(index)
                    val isConfig = info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0
                    if (!isConfig && info.size > 0 && muxerStarted && buffer != null) {
                        if (firstPtsUs < 0) firstPtsUs = info.presentationTimeUs
                        info.presentationTimeUs -= firstPtsUs
                        buffer.position(info.offset)
                        buffer.limit(info.offset + info.size)
                        mux.writeSampleData(trackIndex, buffer, info)
                        samplesWritten++
                    }
                    codec.releaseOutputBuffer(index, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
                }
                // INFO_TRY_AGAIN_LATER: nothing yet, ask again.
            }
        } catch (e: Exception) {
            Log.e("FloraAR", "Video encoding stopped", e)
        }
    }

    private fun cleanUp(keepFile: Boolean) {
        runCatching { encoder?.stop() }
        runCatching { encoder?.release() }
        runCatching { inputSurface?.release() }
        if (muxerStarted) runCatching { muxer?.stop() }
        runCatching { muxer?.release() }
        runCatching { fileDescriptor?.close() }
        uri?.let { savedUri ->
            runCatching {
                if (keepFile) {
                    val done = ContentValues().apply { put(MediaStore.Video.Media.IS_PENDING, 0) }
                    activity.contentResolver.update(savedUri, done, null, null)
                } else {
                    activity.contentResolver.delete(savedUri, null, null)
                }
            }
        }
        encoder = null
        inputSurface = null
        muxer = null
        fileDescriptor = null
        uri = null
        drainThread = null
        frameBitmap = null
        muxerStarted = false
        trackIndex = -1
        firstPtsUs = -1L
    }

    companion object {
        private const val VIDEO_WIDTH = 720
    }
}

/** The AR view's TextureView, wherever Compose put it. */
private fun findTextureView(view: View): TextureView? {
    if (view is TextureView) return view
    if (view is ViewGroup) {
        for (i in 0 until view.childCount) {
            findTextureView(view.getChildAt(i))?.let { return it }
        }
    }
    return null
}