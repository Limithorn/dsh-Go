package io.github.ccch1mneyyy.dsh_app

import android.Manifest
import android.app.PictureInPictureParams
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Color
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.util.Rational
import android.view.Display
import android.view.KeyEvent
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel
import io.github.ccch1mneyyy.dsh_app.companion.CompanionAssistant
import io.github.ccch1mneyyy.dsh_app.launch.LaunchScreen
import io.github.ccch1mneyyy.dsh_app.launch.LaunchThemeSync
import io.github.ccch1mneyyy.dsh_app.phone.PhoneControl
import io.github.ccch1mneyyy.dsh_app.remote.RemoteBackgroundService
import io.github.ccch1mneyyy.dsh_app.runtime.AndroidBackgroundProtection
import io.github.ccch1mneyyy.dsh_app.runtime.LaunchStart
import io.github.ccch1mneyyy.dsh_app.text.CachedTextActions
import java.lang.ref.WeakReference
import java.util.TimeZone

class MainActivity : FlutterActivity() {
    private var appChannel: MethodChannel? = null
    private val assistantMain = Handler(Looper.getMainLooper())
    private var assistantYield: MethodChannel.Result? = null
    private val assistantYieldTimeout = Runnable { finishAssistantYield(false) }

    // fork(call): 正在语音通话（由 Dart 侧的 call setCallActive 告知），
    // 按 home 时据此决定是否缩成画中画。
    private var callActive = false

    // fork(call): 通话时屏幕靠近脸就熄（耗电和误触都省了），挂断释放。
    private var proxWake: PowerManager.WakeLock? = null

    /** The selection toolbar's text actions, asked of the engine once (see [CachedTextActions]). */
    private var textActions: CachedTextActions? = null

    /**
     * One engine per process, outliving this activity: swiping the app away from recents keeps
     * Dart running, and with it the event subscriptions behind turn-finished / needs-you
     * notifications. Plugins are registered once, with the engine.
     */
    override fun provideFlutterEngine(context: Context): FlutterEngine = DshFlutterEngine.getOrCreate(context)

    override fun shouldDestroyEngineWithHost(): Boolean = false

    /**
     * This activity's own <meta-data> (normal theme, Flutter deep linking off), whichever launcher
     * alias opened it: Flutter reads it for getComponentName(), which is the alias — that has
     * none of it, and is disabled once the user picks another 桌面图标 (icons/).
     */
    override fun getMetaData(): Bundle? =
        packageManager.getActivityInfo(ComponentName(this, MainActivity::class.java), PackageManager.GET_META_DATA).metaData

    override fun onCreate(savedInstanceState: Bundle?) {
        // 「打开 App 时自动启动」: DSH boots while Flutter starts, not after its first frame.
        LaunchStart.onActivityCreate(this)
        // 启动画面: the first activity of a cold start hands the system's launch window to Dart's.
        val launchVariant = LaunchScreen.onActivityCreate(this, coldDart = FlutterEngineCache.getInstance().get(ENGINE_ID) == null)
        // Recreated, or reopened from recents: the launch intent is an old notification tap or
        // link that was handled back then. Don't let the plugins route it again.
        if (savedInstanceState != null || intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) {
            intent.action = Intent.ACTION_MAIN
            intent.replaceExtras(Bundle())
        }
        super.onCreate(savedInstanceState)
        // Fully transparent system bars, no OEM scrim behind the gesture handle.
        window.statusBarColor = Color.TRANSPARENT
        window.navigationBarColor = Color.TRANSPARENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isNavigationBarContrastEnforced = false
            window.isStatusBarContrastEnforced = false
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) window.setDecorFitsSystemWindows(false)
        // The app's sounds follow the media volume (feel/FeelPlugin.kt): Android 8 points idle volume
        // keys at the ringer, 9 and later already at media.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) volumeControlStream = AudioManager.STREAM_MUSIC
        current = WeakReference(this)
        // After LaunchScreen read what this launch's splash showed: the next ones show the icon
        // (and launch screen) chosen now (Android 13+), off the UI thread.
        LaunchThemeSync.syncAsync(this, preReadVariant = launchVariant)
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        cachedMaxMode = null
        // Light / dark: a custom launch screen's plain splash colour (the page's) may change with it.
        LaunchThemeSync.syncAsync(this)
        // The language: other apps' text actions are named in it.
        textActions?.forget()
    }

    override fun onStart() {
        startedCount++
        super.onStart()
        RemoteBackgroundService.onHostStarted(applicationContext)
        AndroidBackgroundProtection.get(this).setAppVisible(true)
    }

    override fun onStop() {
        startedCount = (startedCount - 1).coerceAtLeast(0)
        RemoteBackgroundService.onHostStopped()
        AndroidBackgroundProtection.get(this).setAppVisible(false)
        super.onStop()
        PhoneControl.peek()?.onAppVisibilityChanged(resumed = false)
        finishAssistantYield(true)
    }

    override fun onResume() {
        super.onResume()
        io.github.ccch1mneyyy.dsh_app.companion.CompanionNoticesPlugin.refreshBindingIfEnabled(this)
        io.github.ccch1mneyyy.dsh_app.phone.background.BackgroundControl.peek()?.let { bg ->
            (PhoneControl.peek()?.background ?: bg).restoreKeptChannel()
        }
        PhoneControl.peek()?.onAppVisibilityChanged(resumed = true)
        inForeground = true
        // Another app may have been changed meanwhile.
        textActions?.forget()
        applyRefreshRate()
        // fork(call): 锁屏回来了：从「锁屏不算后台」改回正常判断。
        appChannel?.invokeMethod("callScreenLocked", false)
        // fork(call): 回到前台就把 PiP 的 autoEnter 与当前通话状态重新对齐。
        // setCallActive(false) 那次 setPictureInPictureParams 可能因 Activity
        // 当时不在前台而没落上去，系统会一直记着 autoEnter=true；那样即使
        // 根本没有通话，下一次按返回/home 也会自动把页面缩成小窗。
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            runCatching {
                setPictureInPictureParams(
                    PictureInPictureParams.Builder()
                        .setAspectRatio(Rational(3, 4))
                        .setAutoEnterEnabled(callActive)
                        .build(),
                )
            }
        }
    }

    /**
     * The window's preferred display mode, from the in-app refresh-rate setting.
     *
     * `preferredDisplayModeId = 0` means "no preference": the system picks, and its own
     * refresh-rate setting and power saving still decide. Apps that never ask stay at 60 or
     * 90 Hz on some 120 Hz phones (OriginOS, HyperOS, ColorOS); once an app does ask, those
     * systems show their per-app switch as an in-app setting – hence the setting in 设置 › 性能.
     *
     * auto: fastest mode while Flutter is producing frames, released after the last one.
     * max: pinned. system: never declared.
     */
    private fun applyRefreshRate() {
        val want = if (inForeground && (refreshMode == "max" || (refreshMode != "system" && framesActive))) {
            maxDisplayMode()
        } else null
        val target = want?.modeId ?: 0
        if (window.attributes.preferredDisplayModeId != target) {
            window.attributes = window.attributes.apply { preferredDisplayModeId = target }
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        val cached = votedView?.get()
        val view = if (cached != null && cached.isAttachedToWindow) {
            cached
        } else {
            flutterSurfaceView(findViewById<View>(FlutterActivity.FLUTTER_VIEW_ID)) ?: return
        }
        if (view !== cached) {
            votedView = WeakReference(view)
            // Coming back from the background, onResume runs before the surface is made again.
            view.holder.addCallback(object : SurfaceHolder.Callback {
                override fun surfaceCreated(holder: SurfaceHolder) = applyRefreshRate()
                override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}
                override fun surfaceDestroyed(holder: SurfaceHolder) {}
            })
        }
        val surface = view.holder.surface
        if (surface.isValid) surface.setFrameRate(want?.refreshRate ?: 0f, Surface.FRAME_RATE_COMPATIBILITY_DEFAULT)
    }

    private fun maxDisplayMode(): Display.Mode? {
        @Suppress("DEPRECATION")
        val display = windowManager.defaultDisplay
        val now = display.mode
        val cached = cachedMaxMode
        if (cached != null && display.displayId == cachedDisplayId &&
            now.physicalWidth == cachedWidth && now.physicalHeight == cachedHeight) {
            return cached
        }
        val best = display.supportedModes
            .filter { it.physicalWidth == now.physicalWidth && it.physicalHeight == now.physicalHeight }
            .maxByOrNull { it.refreshRate }
        cachedDisplayId = display.displayId
        cachedWidth = now.physicalWidth
        cachedHeight = now.physicalHeight
        cachedMaxMode = best
        return best
    }

    private var cachedMaxMode: Display.Mode? = null
    private var cachedDisplayId: Int = Display.INVALID_DISPLAY
    private var cachedWidth: Int = 0
    private var cachedHeight: Int = 0

    /** Flutter's SurfaceView, which [applyRefreshRate] also votes on. */
    private var votedView: WeakReference<SurfaceView>? = null

    private fun flutterSurfaceView(view: View?): SurfaceView? {
        if (view is SurfaceView) return view
        if (view is ViewGroup) {
            for (index in 0 until view.childCount) {
                flutterSurfaceView(view.getChildAt(index))?.let { return it }
            }
        }
        return null
    }

    override fun onPause() {
        inForeground = false
        // fork(call): 通话中锁屏：Activity 被盖住了，但麦克风还在（麦克风类型的前台服务撑着）。
        // 告诉 Dart 这种情况不算「切到后台」，否则通话会自己结束——
        // 之前锁屏叫醒后界面刚出来、一秒就退，就是这个。
        if (callActive) {
            val locked = runCatching {
                getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked == true
            }.getOrDefault(false)
            if (locked) appChannel?.invokeMethod("callScreenLocked", true)
        }
        // fork(call): 画中画里不能停帧：小窗是活的，停帧就是画面定在那儿不动。
        if (!isInPictureInPictureMode) {
            framesActive = false
        }
        applyRefreshRate()
        super.onPause()
        PhoneControl.peek()?.onAppVisibilityChanged(resumed = false)
    }

    // fork(call): 语音通话进行中按 home / 切到别的 App：直接缩成画中画，而不是退到后台。
    // 退到后台麦克风会被系统掉，通话就断了（画中画里的 Activity 仍算可见）。
    override fun onUserLeaveHint() {
        if (callActive) enterPip()
        super.onUserLeaveHint()
    }

    // fork(call): 画中画进出时告诉 Dart：小窗里要换成简版布局。
    // 同时把渲染重新打开：进小窗那一刻 onPause 可能已经把帧停了。
    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        if (isInPictureInPictureMode) {
            framesActive = true
            inForeground = true
            applyRefreshRate()
        }
        appChannel?.invokeMethod("pictureInPictureChanged", isInPictureInPictureMode)
    }

    // fork(call): 缩成画中画；系统或机型不支持时返回 false。
    private fun enterPip(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        if (!packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) return false
        return try {
            enterPictureInPictureMode(
                PictureInPictureParams.Builder().setAspectRatio(Rational(3, 4)).build(),
            )
        } catch (_: Exception) {
            false
        }
    }

    // fork(call): 通话中音量键直调媒体流。未被 Activity 消费的音量键在
    // MODE_IN_COMMUNICATION 下会被 AudioService 按通话模式强行交给
    // STREAM_VOICE_CALL（getActiveStreamType 只看 mode，setVolumeControlStream
    // 的建议不生效——真机 dumpsys：VOICE_CALL 7→4→5，MUSIC 一直不动，旧线的
    // volumeControlStream 方案等于没写），而 Pixel 的通话音量是 HAL 固定增益、
    // 推不动；通话 TTS（媒体用法）真正跟随的是媒体音量。通话中把键在到达系统
    // 之前消费掉、改调 STREAM_MUSIC，滑杆、按键、听感三者才对得上。挂断后不再
    // 消费，按键回到系统默认；画中画小窗不收按键，走系统默认，不在此处理。
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (callActive &&
            (event.keyCode == KeyEvent.KEYCODE_VOLUME_UP || event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN)
        ) {
            if (event.action == KeyEvent.ACTION_DOWN) {
                val direction =
                    if (event.keyCode == KeyEvent.KEYCODE_VOLUME_UP) AudioManager.ADJUST_RAISE
                    else AudioManager.ADJUST_LOWER
                runCatching {
                    getSystemService(AudioManager::class.java)?.adjustStreamVolume(
                        AudioManager.STREAM_MUSIC,
                        direction,
                        AudioManager.FLAG_SHOW_UI,
                    )
                }
            }
            // 长按的重复 DOWN 各调一格（与系统按住滑动的节奏一致）；UP 也吞掉，不留漏网键。
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    private fun finishAssistantYield(stopped: Boolean) {
        assistantMain.removeCallbacks(assistantYieldTimeout)
        assistantYield?.success(stopped)
        assistantYield = null
    }

    /** Per activity: the handler acts on this activity, so it goes with it (see [cleanUpFlutterEngine]). */
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        textActions = CachedTextActions.install(flutterEngine)
        appChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dsh/app")
        appChannel!!.setMethodCallHandler { call, result ->
            when (call.method) {
                "getTimeZoneId" -> result.success(TimeZone.getDefault().id)
                "companionAssistantStatus" -> result.success(mapOf(
                    "selected" to CompanionAssistant.selected(this),
                    "sharePage" to CompanionAssistant.sharePage(this),
                    "calendarAllowed" to (checkSelfPermission(Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED),
                ))
                "requestCompanionCalendar" -> {
                    requestPermissions(arrayOf(Manifest.permission.READ_CALENDAR), CALENDAR_PERMISSION_REQUEST)
                    result.success(null)
                }
                "openCompanionPermissions" -> {
                    startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)))
                    result.success(null)
                }
                "configureCompanionAssistantPage" -> {
                    CompanionAssistant.setSharePage(this, call.arguments as Boolean)
                    result.success(null)
                }
                "openCompanionAssistantSettings" -> result.success(CompanionAssistant.openSettings(this))
                "yieldCompanionAssistant" -> {
                    if (!inForeground) {
                        result.success(true)
                    } else {
                        assistantYield = result
                        if (moveTaskToBack(true)) assistantMain.postDelayed(assistantYieldTimeout, 2_000)
                        else finishAssistantYield(false)
                    }
                }
                "initializePairingScanner" -> {
                    try {
                        io.github.ccch1mneyyy.dsh_app.mlkit.MlKitRuntime.initialize(applicationContext)
                        result.success(null)
                    } catch (_: Exception) {
                        result.error("scanner_initialization_failed", "The barcode scanner could not be initialized", null)
                    }
                }
                // A browser sign-in finished (a Custom Tab on top of this task): clearing down
                // to this activity closes the tab and shows the app again.
                // 设置 → 性能 → 刷新率: auto | max | system, and whether Flutter is drawing.
                "setRefreshRateMode" -> {
                    when (call.argument<String>("mode")) {
                        "auto", "max", "system" -> refreshMode = call.argument<String>("mode")!!
                    }
                    applyRefreshRate()
                    result.success(null)
                }
                "setFrameActive" -> {
                    framesActive = call.argument<Boolean>("active") ?: framesActive
                    applyRefreshRate()
                    result.success(null)
                }
                "bringToFront" -> {
                    startActivity(
                        Intent(this, MainActivity::class.java)
                            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                    )
                    result.success(null)
                }
                // fork(call): 语音通话, shrink the whole app into a system window over other apps, so
                // the call keeps the microphone (a picture-in-picture activity still counts
                // as visible) and the conversation is one tap away. Returns false when the
                // system or the device does not allow it.
                "enterPictureInPicture" -> result.success(enterPip())
                // fork(call): Whether the system has picture-in-picture for this app at all.
                "pictureInPictureAvailable" -> {
                    val available = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                        packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
                    result.success(available)
                }
                // fork(call): 通话页告诉原生现在是不是在通话，按 home 时据此决定要不要缩成小窗。
                "setCallActive" -> {
                    callActive = call.argument<Boolean>("active") ?: false
                    // 通话常驻通知不再由这里发：上游 1.7 的 VoiceCallService 自己是前台
                    // 服务，它的通知（dsh-voice-call，带静音/挂断/计时）就是通话通知。
                    // 两条同时挂是纯重复，已在 2026-12-06 退掉 fork 的 CallNotification。
                    // callActive 本身要留：下面 Android 12+ 的 autoEnter 画中画靠它。
                    // Android 12 起该用 autoEnter：事先告诉系统「我在通话」，
                    // 人一按 home 它自己就缩成小窗。onUserLeaveHint 里再调一次
                    // 在 12+ 上容易被当成「Activity 已经走了」而失败，
                    // 这就是之前按 home 后小窗没出来的原因。
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        runCatching {
                            setPictureInPictureParams(
                                PictureInPictureParams.Builder()
                                    .setAspectRatio(Rational(3, 4))
                                    .setAutoEnterEnabled(callActive)
                                    .build(),
                            )
                        }
                    }
                    result.success(null)
                }
                // fork(call): 通话页的屏幕行为：锁竖屏（通话时转横屏只会让按钮错位），
                // 并持一个 PROXIMITY_SCREEN_OFF 唤醒锁——手机贴到耳边就熄屏。
                "setCallScreen" -> {
                    val on = call.argument<Boolean>("on") ?: false
                    if (on) {
                        runCatching { requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_PORTRAIT }
                        // 锁屏时也要能亮起来把通话页显出来（唤醒词在锁屏时叫醒要靠它们），
                        // 否则 bringToFront 被锁屏挡住，看起来就是「锁屏不能唤醒」。
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                            runCatching {
                                setShowWhenLocked(true)
                                setTurnScreenOn(true)
                            }
                        } else {
                            @Suppress("DEPRECATION")
                            runCatching {
                                window.addFlags(
                                    android.view.WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                                        android.view.WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON,
                                )
                            }
                        }
                        if (proxWake == null) {
                            runCatching {
                                val pm = getSystemService(PowerManager::class.java)
                                proxWake = pm?.newWakeLock(
                                    PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK,
                                    "dsh:call-proximity",
                                )?.apply {
                                    setReferenceCounted(false)
                                    acquire()
                                }
                            }
                        }
                    } else {
                        runCatching { requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                            runCatching {
                                setShowWhenLocked(false)
                                setTurnScreenOn(false)
                            }
                        }
                        runCatching { proxWake?.release() }
                        proxWake = null
                    }
                    result.success(null)
                }
                // fork(call): 整页通话被收起（返回键/收起键）时调一次。锁屏亮屏时通话页靠
                // showWhenLocked 浮在 keyguard 之上，按返回只是把它收成卡片，底下的
                // 对话页仍顶着锁屏显示，要按第二次才回到锁屏。这里在收起之际撤掉
                // 那两个 flag，keyguard 立刻盖上来：一次返回就回锁屏，解锁后是对话页。
                //
                // 是否锁屏由原生判断——showWhenLocked 时 Activity 处于 resumed，
                // Dart 侧收不到 onPause 的"锁屏"通知，判不准。没锁屏则什么都不做，
                // 免得破坏正常收起后的卡片态和唤醒词锁屏叫醒。
                "leaveCallToLock" -> {
                    val locked = runCatching {
                        getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked == true
                    }.getOrDefault(false)
                    if (locked) {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                            runCatching {
                                setShowWhenLocked(false)
                                setTurnScreenOn(false)
                            }
                        } else {
                            @Suppress("DEPRECATION")
                            runCatching {
                                window.clearFlags(
                                    android.view.WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                                        android.view.WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON,
                                )
                            }
                        }
                    }
                    result.success(locked)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        finishAssistantYield(false)
        appChannel?.setMethodCallHandler(null)
        appChannel = null
        textActions = null
        votedView = null
        cachedMaxMode = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    // Back on the home screen sends the app to the background instead of finishing the activity
    // (Android 12's default for launcher roots): coming back finds it as it was.
    // fork(call): A call must not go to the background that way: the back key does not fire
    // onUserLeaveHint, so autoEnter never runs, the microphone is taken away and
    // every spoken sentence fails to reach the conversation afterwards. Dart
    // asks for PiP itself when 收起; this is the fallback for any other pop.
    override fun popSystemNavigator(): Boolean {
        if (callActive && enterPip()) return true
        return moveTaskToBack(true)
    }

    /** Flutter produced motion frames recently (owned solely by RefreshRateService in auto mode). */
    private var framesActive = false

    companion object {
        private const val ENGINE_ID = "dsh-main"
        private const val CALENDAR_PERMISSION_REQUEST = 441

        /** 设置 › 性能 › 刷新率; the Flutter side owns the stored choice. */
        private var refreshMode = "auto"

        /** Number of started [MainActivity] instances (between onStart and onStop). */
        @Volatile var startedCount = 0
            private set

        /** The activity is started (visible even while a dialog pauses it). */
        val isStarted: Boolean get() = startedCount > 0

        /** The app is on screen (resumed). */
        @Volatile var inForeground = false
            private set

        /** The activity now, for what needs one later (the splash theme of the next launches). */
        @Volatile var current: WeakReference<MainActivity>? = null
            private set
    }
}
