import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:camera/camera.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';
import 'package:video_player/video_player.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';

import 'ai_service.dart';
import 'settings_page.dart';
import 'error_log_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // برای این‌که پخش صدا با خاموش شدن صفحه قطع نشود
  await AudioPlayer.global.setAudioContext(AudioContext(
    android: AudioContextAndroid(
      isSpeakerphoneOn: false,
      stayAwake: true,
      contentType: AndroidContentType.music,
      usageType: AndroidUsageType.media,
      audioFocus: AndroidAudioFocus.gain,
    ),
  ));
  runApp(const AccessibleMediaRecorderApp());
}

/// فایل انتخاب‌شده؛ folder فقط وقتی پر است که فایل از داخل یک پوشه آمده باشد
class PickedMedia {
  final String path;
  final String name;
  final String? folder;
  PickedMedia(this.path, this.name, [this.folder]);
}

const _audioExts = {
  'mp3', 'm4a', 'aac', 'wav', 'ogg', 'opus', 'flac', 'amr', 'wma', '3gp', 'mka'
};
const _videoExts = {'mp4', 'mkv', 'mov', 'avi', 'webm', '3gp', 'm4v', 'ts', 'flv'};

/// انتخاب چند فایل یا یک پوشه (با زیرپوشه‌ها)
Future<List<PickedMedia>> pickMedia(BuildContext context,
    {required bool video}) async {
  final choice = await showDialog<String>(
    context: context,
    builder: (c) => SimpleDialog(
      title: const Text('انتخاب از'),
      children: [
        SimpleDialogOption(
          onPressed: () => Navigator.pop(c, 'files'),
          child: const Text('انتخاب یک یا چند فایل'),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(c, 'folder'),
          child: const Text('انتخاب یک پوشه'),
        ),
      ],
    ),
  );
  if (choice == null) return [];
  const start = '/storage/emulated/0/acc-rec';
  if (choice == 'files') {
    final res = await FilePicker.platform.pickFiles(
      type: video ? FileType.video : FileType.audio,
      allowMultiple: true,
      initialDirectory: start,
    );
    if (res == null) return [];
    return [
      for (final f in res.files)
        if (f.path != null) PickedMedia(f.path!, f.name)
    ];
  }
  final dirPath = await FilePicker.platform.getDirectoryPath(
    initialDirectory: start,
  );
  if (dirPath == null) return [];
  await Permission.manageExternalStorage.request();
  final exts = video ? _videoExts : _audioExts;
  final root = Directory(dirPath);
  final rootName = dirPath.split('/').where((e) => e.isNotEmpty).last;
  final out = <PickedMedia>[];
  try {
    final list = await root
        .list(recursive: true, followLinks: false)
        .where((e) => e is File)
        .toList();
    list.sort((a, b) => a.path.compareTo(b.path));
    for (final e in list) {
      final name = e.path.split('/').last;
      final dot = name.lastIndexOf('.');
      if (dot < 0 || !exts.contains(name.substring(dot + 1).toLowerCase())) {
        continue;
      }
      var rel = e.path.substring(dirPath.length);
      rel = rel.substring(0, rel.length - name.length);
      rel = rel.replaceAll(RegExp(r'^/+|/+$'), '');
      out.add(PickedMedia(e.path, name, rel.isEmpty ? rootName : '$rootName/$rel'));
    }
  } catch (_) {}
  if (out.isEmpty && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('در این پوشه فایل مناسبی پیدا نشد')));
  }
  return out;
}

class AccessibleMediaRecorderApp extends StatelessWidget {
  const AccessibleMediaRecorderApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'فایل چند رسانه‌ای دسترس پذیر',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
      locale: const Locale('fa', 'IR'),
      supportedLocales: const [Locale('fa', 'IR')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: const HomePage(),
      ),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _tab = 0;
  final GlobalKey<_RecordTabState> _recordKey = GlobalKey<_RecordTabState>();
  final GlobalKey<_EditTabState> _editKey = GlobalKey<_EditTabState>();
  final GlobalKey<_ConvertTabState> _convertKey =
      GlobalKey<_ConvertTabState>();

  // اگر در برگه‌ی فعلی کار نیمه‌تمامی وجود داشته باشد، قبل از جابه‌جایی تایید می‌گیرد
  Future<bool> _confirmLeaveCurrentTabIfNeeded() async {
    final hasWork = _tab == 0
        ? (_recordKey.currentState?.hasUnsavedWork() ?? false)
        : _tab == 1
            ? (_editKey.currentState?.hasUnsavedWork() ?? false)
            : (_convertKey.currentState?.hasUnsavedWork() ?? false);
    if (!hasWork) return true;
    final sure = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('رفتن به برگه دیگر'),
        content: const Text(
            'کاری که در این برگه نیمه‌تمام است ذخیره نشده و با رفتن به برگه دیگر از بین می‌رود. ادامه می‌دهید؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('بله، ادامه بده'),
          ),
        ],
      ),
    );
    return sure == true;
  }

  Future<void> _confirmExit() async {
    final sure = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('خروج از برنامه'),
        content: const Text(
            'همه‌ی اطلاعات ذخیره‌نشده پاک می‌شود و برنامه بسته می‌شود. ادامه می‌دهید؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('خروج'),
          ),
        ],
      ),
    );
    if (sure == true) {
      SystemNavigator.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('فایل چند رسانه‌ای دسترس پذیر'),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.menu),
            tooltip: 'منو',
            onSelected: (v) {
              if (v == 'settings') {
                Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const SettingsPage()));
              } else if (v == 'errors') {
                Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const ErrorLogPage()));
              } else if (v == 'help') {
                Navigator.of(context)
                    .push(MaterialPageRoute(builder: (_) => const HelpPage()));
              } else if (v == 'exit') {
                _confirmExit();
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'settings', child: Text('تنظیمات')),
              PopupMenuItem(value: 'errors', child: Text('خطاهای اخیر')),
              PopupMenuItem(value: 'help', child: Text('راهنما')),
              PopupMenuItem(value: 'exit', child: Text('خروج')),
            ],
          ),
        ],
      ),
      body: _tab == 0
          ? RecordTab(key: _recordKey)
          : _tab == 1
              ? EditTab(key: _editKey)
              : ConvertTab(key: _convertKey),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _tab,
        onTap: (i) async {
          if (i == _tab) return;
          final ok = await _confirmLeaveCurrentTabIfNeeded();
          if (ok && mounted) setState(() => _tab = i);
        },
        items: const [
          BottomNavigationBarItem(icon: Icon(Icons.mic), label: 'ضبط'),
          BottomNavigationBarItem(icon: Icon(Icons.content_cut), label: 'ویرایش'),
          BottomNavigationBarItem(icon: Icon(Icons.swap_horiz), label: 'تبدیل'),
        ],
      ),
    );
  }
}

/// صفحه‌ی راهنما: شرح کوتاه و مرحله‌ای نحوه‌ی کار با هر دو برگه
class HelpPage extends StatelessWidget {
  const HelpPage({super.key});

  static const String _guideText = '''بخش ۱: معرفی

این برنامه سه برگه دارد: برگه ضبط، برگه ویرایش و برگه تبدیل. با کلیدهای پایین صفحه بین این دو جابه‌جا می‌شوید.

بخش ۲: برگه ضبط

ابتدا با دکمه‌های رادیویی صدا یا تصویر را انتخاب کنید؛ این انتخاب فقط وقتی چیزی در حال ضبط نیست قابل تغییر است. با زدن کلید شروع ضبط، سه ثانیه شمارش معکوس انجام می‌شود و سپس ضبط آغاز می‌شود. همان کلید در حین ضبط به توقف موقت تبدیل می‌شود و با زدن دوباره‌اش ضبط ادامه می‌یابد. کلید جداگانه‌ای برای پایان کامل ضبط هست؛ بعد از پایان، کلید ذخیره فعال می‌شود و با زدنش پنجره‌ای برای وارد کردن نام فایل باز می‌شود. فایل نهایی در پوشه‌ی acc-rec در حافظه‌ی گوشی ذخیره می‌شود.

در حالت تصویر، پیش‌نمایش زنده‌ی دوربین در وسط صفحه نشان داده می‌شود و صدا و تصویر با هم ضبط می‌شوند.

ضبط با یک سرویس پیش‌زمینه انجام می‌شود، یعنی حتی با خاموش کردن صفحه یا خروج موقت از برنامه متوقف نمی‌شود. یک ترفند مفید برای ضبط صدا این است که بعد از شروع ضبط، صفحه را خاموش کنید تا صدای صفحه‌خوان ناخواسته در فایل ضبط نشود؛ با روشن شدن دوباره‌ی صفحه، برنامه ضبط را خودش موقتاً متوقف می‌کند تا پیش از ادامه، فرصت بررسی وضعیت داشته باشید. برای ضبط تصویر این ترفند مناسب نیست، چون تا زمانی که صفحه دوباره روشن شود، ضبط تصویر همچنان ادامه دارد؛ در این حالت بهتر است از همان کلید توقف موقت که به‌طور خودکار کانون صفحه‌خوان روی آن است استفاده کنید، بدون نیاز به جست‌وجوی صفحه.

بخش ۳: برگه ویرایش

ابتدا نوع فایل، صدا یا تصویر، را انتخاب کنید و با کلید باز کردن فایل، فایل مورد نظر را از حافظه‌ی گوشی انتخاب کنید. برای فایل تصویری، پیش‌نمایش آن در وسط صفحه نشان داده می‌شود. با کلید انصراف در ردیف پایین، همه‌ی انتخاب‌های قبلی پاک می‌شود و صفحه مانند قبل از انتخاب فایل برمی‌گردد.

با کلید میانی پخش را شروع یا متوقف کنید. کلیدهای کنار آن، پخش را به اندازه‌ی مقدار نوشته‌شده در جعبه‌ی گام، به جلو یا عقب می‌برند، و دو کلید در دو انتها برای پرش مستقیم به ابتدا یا انتهای فایل هستند.

برای بریدن بخشی از فایل، در لحظه‌ی شروع بخش موردنظر کلید علامت‌گذاری را بزنید و در لحظه‌ی پایان همان بخش دوباره همان کلید را بزنید تا قطعه کامل شود. می‌توانید چند قطعه از یک فایل انتخاب کنید؛ هنگام برش، همه‌ی قطعه‌ها پشت سر هم در یک فایل خروجی قرار می‌گیرند. تا وقتی قطعه‌ای انتخاب‌شده یا نیمه‌انتخاب دارید، تغییر بین صدا و تصویر ممکن نیست؛ ابتدا باید قطعه‌ها را برش بزنید و ذخیره کنید یا آن‌ها را کنار بگذارید.

بعد از برش، کلید ذخیره فعال می‌شود و مانند برگه ضبط، پنجره‌ی نام فایل باز می‌شود و نتیجه در همان پوشه‌ی acc-rec ذخیره می‌شود.

بخش ۴: برگه تبدیل

ابتدا یکی از سه حالت صدا، ویدیو یا ویدیو به صدا را انتخاب کنید. با کلید انتخاب فایل، فایل را از گوشی انتخاب کنید تا نام، نوع و اندازه‌ی آن نشان داده شود. سپس از فهرست تبدیل‌های مجاز یکی را انتخاب کنید؛ کنار هر مورد اندازه‌ی تقریبی فایل خروجی نوشته شده است. با کلید انجام شود، فایل تبدیل‌شده با همان نام فایل اصلی و پسوند جدید در پوشه‌ی acc-rec ساخته می‌شود. در هر حالت سه گزینه کمترین سایز، متعادل و کیفیت بالا هست؛ صدا به mp3 و ویدیو به mp4 با فشرده‌سازی بهتر تبدیل می‌شود. تبدیل ویدیو ممکن است چند دقیقه طول بکشد.

بخش ۵: نکته‌های کلی

اگر کاری نیمه‌تمام در حال ضبط یا ویرایش باشد و بخواهید به برگه‌ی دیگر بروید، برنامه پیش از رها کردن آن کار، تاییدتان را می‌خواهد.

کلید بالای صفحه با نماد خروج، برنامه را می‌بندد و هر اطلاعات ذخیره‌نشده را پاک می‌کند؛ پیش از خروج هم یک بار تاییدتان خواسته می‌شود.''';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('راهنما')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Text(
          _guideText,
          style: Theme.of(context).textTheme.bodyLarge,
        ),
      ),
    );
  }
}

/// تب ضبط: انتخاب صدا/تصویر، شروع با ۳ ثانیه تأخیر، مکث و ادامه با کلید صدا یا دکمه، توقف کامل، و ذخیره در پوشه.
class RecordTab extends StatefulWidget {
  const RecordTab({super.key});

  @override
  State<RecordTab> createState() => _RecordTabState();
}

enum _RecState { idle, waiting, recording, paused, finished }

class _RecordTabState extends State<RecordTab> {
  static const MethodChannel _serviceChannel =
      MethodChannel('acc_rec/foreground_service');
  static const MethodChannel _screenChannel =
      MethodChannel('acc_rec/screen_events');

  final AudioRecorder _recorder = AudioRecorder();
  final FocusNode _mainButtonFocus = FocusNode();
  bool _isVideo = false; // false = صدا، true = تصویر
  _RecState _state = _RecState.idle;
  int _countdown = 3;
  Timer? _countdownTimer;
  Timer? _elapsedTimer;
  int _elapsedSeconds = 0;
  String? _tempFile;
  List<CameraDescription>? _cameras;
  CameraController? _cameraController;
  bool _cameraInitializing = false;

  @override
  void initState() {
    super.initState();
    _screenChannel.setMethodCallHandler((call) async {
      if (call.method == 'screenOn' && _state == _RecState.recording) {
        await _pause();
      }
    });
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _elapsedTimer?.cancel();
    _recorder.dispose();
    _cameraController?.dispose();
    _mainButtonFocus.dispose();
    super.dispose();
  }

  // دوربین را برای پیش‌نمایش و ضبط ویدیو آماده می‌کند؛ اگر قبلاً آماده بود کاری نمی‌کند
  Future<void> _initCamera() async {
    if (_cameraController != null) return;
    setState(() => _cameraInitializing = true);
    try {
      _cameras ??= await availableCameras();
      if (_cameras == null || _cameras!.isEmpty) {
        _snack('دوربینی پیدا نشد');
        return;
      }
      final controller = CameraController(
        _cameras!.first,
        ResolutionPreset.medium,
        enableAudio: true,
      );
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() => _cameraController = controller);
    } catch (e) {
      _snack('خطا در راه‌اندازی دوربین');
    } finally {
      if (mounted) setState(() => _cameraInitializing = false);
    }
  }

  Future<void> _disposeCamera() async {
    final controller = _cameraController;
    _cameraController = null;
    await controller?.dispose();
  }

  // با تعویض رادیوی صدا/تصویر، دوربین بر حسب نیاز روشن یا خاموش می‌شود
  Future<void> _setIsVideo(bool video) async {
    if (_state != _RecState.idle || video == _isVideo) return;
    setState(() => _isVideo = video);
    if (video) {
      await _initCamera();
    } else {
      await _disposeCamera();
    }
  }

  // به صفحه اصلی می‌گوید آیا کار نیمه‌تمامی در این برگه هست که با جابه‌جایی از بین می‌رود
  bool hasUnsavedWork() => _state != _RecState.idle;

  Future<bool> _ensurePermission() async {
    if (_isVideo) {
      // ضبط ویدیو هم به دوربین نیاز دارد هم به میکروفون، چون صدای ویدیو هم ضبط می‌شود
      final cam = await Permission.camera.request();
      final mic = await Permission.microphone.request();
      return cam.isGranted && mic.isGranted;
    }
    return await Permission.microphone.request().isGranted;
  }

  void _focusMainButtonNextFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _mainButtonFocus.requestFocus();
    });
  }

  String _formatElapsed() {
    final m = (_elapsedSeconds ~/ 60).toString().padLeft(2, '0');
    final s = (_elapsedSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  void _startElapsedTimer() {
    _elapsedTimer?.cancel();
    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      setState(() => _elapsedSeconds++);
    });
  }

  void _stopElapsedTimer() {
    _elapsedTimer?.cancel();
  }

  Future<void> _startWithDelay() async {
    if (!(await _ensurePermission())) {
      _snack('دسترسی لازم داده نشد');
      return;
    }
    if (_isVideo) {
      if (_cameraController == null || !_cameraController!.value.isInitialized) {
        await _initCamera();
      }
      if (_cameraController == null) {
        _snack('دوربین آماده نیست');
        return;
      }
    }
    final dir = await getApplicationDocumentsDirectory();
    final ext = _isVideo ? 'mp4' : 'm4a';
    final path =
        '${dir.path}/rec_${DateTime.now().millisecondsSinceEpoch}.$ext';
    setState(() {
      _state = _RecState.waiting;
      _countdown = 3;
    });
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) async {
      if (_countdown > 1) {
        setState(() => _countdown--);
        return;
      }
      t.cancel();
      try {
        await Permission.notification.request();
        await _serviceChannel.invokeMethod('start');
        if (_isVideo) {
          // مسیر فایل نهایی را خود بسته‌ی دوربین مشخص می‌کند، بعد از پایان ضبط گرفته می‌شود
          await _cameraController!.startVideoRecording();
        } else {
          await _recorder.start(
              const RecordConfig(encoder: AudioEncoder.aacLc),
              path: path);
        }
        setState(() {
          _state = _RecState.recording;
          _tempFile = _isVideo ? null : path;
          _elapsedSeconds = 0;
        });
        _startElapsedTimer();
        _focusMainButtonNextFrame();
      } catch (e) {
        setState(() => _state = _RecState.idle);
        _snack('خطا در شروع ضبط');
      }
    });
  }

  Future<void> _pause() async {
    try {
      if (_isVideo) {
        await _cameraController?.pauseVideoRecording();
      } else {
        await _recorder.pause();
      }
      _stopElapsedTimer();
      setState(() => _state = _RecState.paused);
      _focusMainButtonNextFrame();
    } catch (e) {
      _snack('خطا در توقف موقت');
    }
  }

  Future<void> _resume() async {
    try {
      if (_isVideo) {
        await _cameraController?.resumeVideoRecording();
      } else {
        await _recorder.resume();
      }
      _startElapsedTimer();
      setState(() => _state = _RecState.recording);
      _focusMainButtonNextFrame();
    } catch (e) {
      _snack('خطا در ادامه ضبط');
    }
  }

  Future<void> _finish() async {
    String? path;
    if (_isVideo) {
      try {
        final file = await _cameraController?.stopVideoRecording();
        path = file?.path;
      } catch (e) {
        _snack('خطا در پایان ضبط ویدیو');
      }
    } else {
      path = await _recorder.stop();
    }
    _stopElapsedTimer();
    await _serviceChannel.invokeMethod('stop');
    setState(() {
      _state = _RecState.finished;
      _tempFile = path ?? _tempFile;
    });
    _snack('ضبط پایان یافت. حالا می‌توانید ذخیره کنید');
  }

  Future<void> _cancelRecording() async {
    _countdownTimer?.cancel();
    _stopElapsedTimer();
    String? path = _tempFile;
    try {
      if (_state == _RecState.recording || _state == _RecState.paused) {
        if (_isVideo) {
          final f = await _cameraController?.stopVideoRecording();
          path = f?.path ?? path;
        } else {
          path = await _recorder.stop() ?? path;
        }
        await _serviceChannel.invokeMethod('stop');
      }
    } catch (_) {}
    try {
      if (path != null) {
        final f = File(path);
        if (await f.exists()) await f.delete();
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _state = _RecState.idle;
      _tempFile = null;
      _elapsedSeconds = 0;
      _countdown = 3;
    });
    _focusMainButtonNextFrame();
    _snack('ضبط لغو شد');
  }

  Future<void> _save() async {
    if (_tempFile == null) return;
    final ext = _tempFile!.split('.').last;
    final defaultBase = 'rec_${DateTime.now().millisecondsSinceEpoch}';
    final controller = TextEditingController(text: defaultBase);
    final chosenBase = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        return AlertDialog(
          title: const Text('نام فایل برای ذخیره'),
          content: TextField(
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(
              labelText: 'نام فایل',
              helperText: 'پسوند فایل (.${ext}) خودکار اضافه می‌شود و ثابت است',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('انصراف'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, controller.text.trim()),
              child: const Text('ذخیره'),
            ),
          ],
        );
      },
    );
    if (chosenBase == null) {
      // کاربر انصراف را انتخاب کرد؛ ضبط کنار گذاشته می‌شود و کلید ذخیره غیرفعال می‌شود
      setState(() {
        _state = _RecState.idle;
        _tempFile = null;
        _elapsedSeconds = 0;
      });
      return;
    }
    if (chosenBase.isEmpty) return;
    final chosen = '$chosenBase.$ext';

    final granted = await Permission.manageExternalStorage.request();
    if (!granted.isGranted) {
      _snack('دسترسی به حافظه داده نشد');
      return;
    }
    try {
      final folder = Directory('/storage/emulated/0/acc-rec');
      if (!await folder.exists()) {
        await folder.create(recursive: true);
      }
      final destPath = '${folder.path}/$chosen';
      await File(_tempFile!).copy(destPath);
      setState(() {
        _state = _RecState.idle;
        _tempFile = null;
        _elapsedSeconds = 0;
      });
      _snack('در پوشه acc-rec ذخیره شد: $chosen');
    } catch (e) {
      _snack('خطا در ذخیره فایل');
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  String _mainButtonLabel() {
    switch (_state) {
      case _RecState.idle:
        return 'شروع ضبط';
      case _RecState.recording:
        return 'توقف موقت';
      case _RecState.paused:
        return 'ادامه ضبط';
      case _RecState.waiting:
        return 'در حال شمارش…';
      case _RecState.finished:
        return 'ضبط تمام شده';
    }
  }

  Future<void> _mainButtonPressed() async {
    switch (_state) {
      case _RecState.idle:
        await _startWithDelay();
        break;
      case _RecState.recording:
        await _pause();
        break;
      case _RecState.paused:
        await _resume();
        break;
      case _RecState.waiting:
      case _RecState.finished:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final canFinish =
        _state == _RecState.recording || _state == _RecState.paused;
    final canSave = _state == _RecState.finished;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              MergeSemantics(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Radio<bool>(
                      value: false,
                      groupValue: _isVideo,
                      onChanged: _state == _RecState.idle
                          ? (v) => _setIsVideo(v ?? false)
                          : null,
                    ),
                    const Text('صدا'),
                  ],
                ),
              ),
              const SizedBox(width: 24),
              MergeSemantics(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Radio<bool>(
                      value: true,
                      groupValue: _isVideo,
                      onChanged: _state == _RecState.idle
                          ? (v) => _setIsVideo(v ?? true)
                          : null,
                    ),
                    const Text('تصویر'),
                  ],
                ),
              ),
            ],
          ),
          Expanded(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_state == _RecState.waiting)
                    Text('ضبط تا $_countdown ثانیه دیگر شروع می‌شود…',
                        style: Theme.of(context).textTheme.titleMedium),
                  if (_state == _RecState.recording ||
                      _state == _RecState.paused)
                    Semantics(
                      label: 'زمان سپری شده ضبط: ${_formatElapsed()}',
                      child: Text(
                        _formatElapsed(),
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                    ),
                  // پیش‌نمایش زنده‌ی دوربین برای حالت تصویر؛ در حالت صدا چیزی نشان داده نمی‌شود
                  if (_isVideo)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: (_cameraController != null &&
                              _cameraController!.value.isInitialized)
                          ? SizedBox(
                              width: MediaQuery.of(context).size.width * 0.75,
                              child: AspectRatio(
                                aspectRatio:
                                    _cameraController!.value.aspectRatio,
                                child: ExcludeSemantics(
                                  child: CameraPreview(_cameraController!),
                                ),
                              ),
                            )
                          : (_cameraInitializing
                              ? const Padding(
                                  padding: EdgeInsets.all(12),
                                  child: CircularProgressIndicator(),
                                )
                              : const SizedBox.shrink()),
                    ),
                ],
              ),
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              Semantics(
                label: _mainButtonLabel(),
                button: true,
                child: FilledButton.icon(
                  focusNode: _mainButtonFocus,
                  icon: Icon(_state == _RecState.recording
                      ? Icons.pause
                      : Icons.fiber_manual_record),
                  label: Text(_mainButtonLabel()),
                  onPressed: _state == _RecState.waiting ||
                          _state == _RecState.finished
                      ? null
                      : _mainButtonPressed,
                ),
              ),
              Semantics(
                label: 'پایان کامل ضبط',
                button: true,
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.stop_circle),
                  label: const Text('پایان ضبط'),
                  onPressed: canFinish ? _finish : null,
                ),
              ),
              Semantics(
                label: 'لغو ضبط و بازگشت به حالت اول',
                button: true,
                child: IconButton.outlined(
                  icon: const Icon(Icons.cancel),
                  tooltip: 'لغو ضبط',
                  onPressed:
                      _state == _RecState.idle ? null : _cancelRecording,
                ),
              ),
              Semantics(
                label: 'ذخیره فایل ضبط شده در پوشه اکسی رک',
                button: true,
                child: FilledButton.icon(
                  icon: const Icon(Icons.save),
                  label: const Text('ذخیره'),
                  onPressed: canSave ? _save : null,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// تب ویرایش: پخش با کنترل‌ها و حالت انتخاب برای برش.
class EditTab extends StatefulWidget {
  const EditTab({super.key});

  @override
  State<EditTab> createState() => _EditTabState();
}

class _EditTabState extends State<EditTab> with WidgetsBindingObserver {
  final AudioPlayer _player = AudioPlayer();
  VideoPlayerController? _videoController;
  // برای جلوگیری از فراخوانی چندباره‌ی پایان پخش ویدیو در هر تیک از لیسنر
  bool _videoCompletedHandled = false;
  final TextEditingController _stepController =
      TextEditingController(text: '5.0');
  bool _isVideo = false; // false = صدا، true = تصویر
  Duration _pos = Duration.zero;
  Duration _len = Duration.zero;
  String? _file;
  // فهرست فایل‌های انتخاب‌شده برای پخش پشت‌سرهم و شماره‌ی فایل جاری
  List<String> _queue = [];
  int _qIndex = 0;
  bool _advancing = false;
  Duration? _pendingStart;
  // هر قطعه‌ی انتخابی به همراه مسیر فایلی که از آن گرفته شده نگه داشته می‌شود
  // تا با باز کردن فایل تازه، قطعه‌های فایل‌های قبلی پاک نشوند
  final List<(String, Duration, Duration)> _selections = [];
  String? _trimmedFile;
  bool _isBusy = false;

  bool get _isPlaying => _isVideo
      ? (_videoController?.value.isPlaying ?? false)
      : _player.state == PlayerState.playing;

  // تا وقتی قطعه‌ای انتخاب‌شده (کامل یا در حال انتخاب) هست، عوض کردن
  // صدا/تصویر مجاز نیست، چون هر کدام پخش‌کننده‌ی جدا و ناسازگار دارند
  bool get _modeLocked => _selections.isNotEmpty || _pendingStart != null;

  // به صفحه اصلی می‌گوید آیا کار نیمه‌تمامی در این برگه هست که با جابه‌جایی از بین می‌رود
  bool hasUnsavedWork() =>
      _selections.isNotEmpty || _pendingStart != null || _trimmedFile != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _player.onPositionChanged.listen((d) {
      if (!_isVideo) setState(() => _pos = d);
    });
    _player.onDurationChanged.listen((d) {
      if (!_isVideo) setState(() => _len = d);
    });
    // بدون این قسمت، بعد از رسیدن پخش به انتها کلیدهای عقب و ابتدا
    // دیگر کار نمی‌کردند چون پخش‌کننده در حالت پایان‌یافته گیر می‌کرد
    _player.onPlayerComplete.listen((_) async {
      if (_isVideo) return;
      // اگر فایل بعدی در فهرست هست، پخش خودکار ادامه پیدا می‌کند
      if (_hasNext) {
        await _goNext(play: true);
        return;
      }
      // بعد از پایان، پخش‌کننده را دوباره به فایل وصل می‌کنیم تا پخش مجدد و پرش کار کند
      if (_file != null) {
        try {
          await _player.stop();
          await _player.setSource(DeviceFileSource(_file!));
          await _player.seek(Duration.zero);
        } catch (_) {}
      }
      if (mounted) setState(() => _pos = Duration.zero);
    });
  }

  // هر تغییر وضعیت ویدیو (پخش، مکث، پیشرفت زمان) از این‌جا دریافت می‌شود
  void _onVideoTick() {
    final controller = _videoController;
    if (!mounted || controller == null) return;
    final value = controller.value;
    setState(() {
      _pos = value.position;
      _len = value.duration;
    });
    // معادل onPlayerComplete برای ویدیو: وقتی پخش به انتها رسید، به ابتدا برگرد
    if (value.duration > Duration.zero && value.position >= value.duration) {
      if (!_videoCompletedHandled) {
        _videoCompletedHandled = true;
        if (_hasNext) {
          _goNext(play: true);
          return;
        }
        controller.seekTo(Duration.zero);
        controller.pause();
      }
    } else {
      _videoCompletedHandled = false;
    }
  }

  // فایل ویدیویی تازه را بارگذاری و به پخش‌کننده‌ی ویدیو وصل می‌کند
  Future<void> _openVideoFile(String path) async {
    final old = _videoController;
    _videoController = null;
    old?.removeListener(_onVideoTick);
    await old?.dispose();
    _videoCompletedHandled = false;
    final controller = VideoPlayerController.file(File(path));
    controller.addListener(_onVideoTick);
    await controller.initialize();
    _videoController = controller;
    _pos = controller.value.position;
    _len = controller.value.duration;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // بعد از روشن شدن دوباره‌ی صفحه، پخش‌کننده را دوباره به فایل وصل می‌کنیم
    // چون در نسخه‌ی قبل کلیدهای کنترل پس از خاموش و روشن شدن صفحه از کار می‌افتادند
    if (state == AppLifecycleState.resumed && _file != null) {
      _reconnectPlayer();
    }
  }

  Future<void> _reconnectPlayer() async {
    final resumeAt = _pos;
    if (_isVideo) {
      final wasPlaying = _videoController?.value.isPlaying ?? false;
      try {
        await _openVideoFile(_file!);
        await _videoController?.seekTo(resumeAt);
        if (wasPlaying) {
          await _videoController?.play();
        }
      } catch (_) {
        // اگر وصل شدن دوباره ناموفق بود، حداقل رابط کاربری قفل نمی‌ماند
      }
    } else {
      final wasPlaying = _player.state == PlayerState.playing;
      try {
        await _player.setSource(DeviceFileSource(_file!));
        await _player.seek(resumeAt);
        if (wasPlaying) {
          await _player.resume();
        }
      } catch (_) {
        // اگر وصل شدن دوباره ناموفق بود، حداقل رابط کاربری قفل نمی‌ماند
      }
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _player.dispose();
    _videoController?.removeListener(_onVideoTick);
    _videoController?.dispose();
    _stepController.dispose();
    super.dispose();
  }

  double get _stepSeconds =>
      double.tryParse(_stepController.text.replaceAll(',', '.')) ?? 5.0;

  // با عوض شدن نوع صدا/تصویر، چون هر کدام پخش‌کننده‌ی جدا دارند،
  // فایل و وضعیت پخش قبلی برای جلوگیری از ناهماهنگی پاک می‌شود
  // (قطعه‌های قبلاً انتخاب‌شده از فایل‌های دیگر دست‌نخورده باقی می‌مانند)
  Future<void> _switchMode(bool video) async {
    if (video == _isVideo || _modeLocked) return;
    await _player.pause();
    await _videoController?.pause();
    setState(() {
      _isVideo = video;
      _file = null;
      _queue = [];
      _qIndex = 0;
      _pendingStart = null;
      _trimmedFile = null;
      _pos = Duration.zero;
      _len = Duration.zero;
    });
  }

  // انصراف: همه‌ی انتخاب‌ها و فایل باز را پاک می‌کند و صفحه مانند قبل از انتخاب فایل می‌شود
  Future<void> _cancelEdit() async {
    if (_isBusy) return;
    await _player.stop();
    await _videoController?.pause();
    final old = _videoController;
    setState(() {
      _videoController = null;
      _file = null;
      _queue = [];
      _qIndex = 0;
      _pendingStart = null;
      _trimmedFile = null;
      _selections.clear();
      _pos = Duration.zero;
      _len = Duration.zero;
    });
    await old?.dispose();
  }

  bool get _hasNext => _qIndex + 1 < _queue.length;

  // فایل داده‌شده را بارگذاری می‌کند و در صورت نیاز پخش را شروع می‌کند
  Future<void> _loadFile(String path, {bool play = false}) async {
    _file = path;
    // یک شروع ناتمام از فایل قبلی معنایی در فایل تازه ندارد، لغو می‌شود
    // اما قطعه‌های قبلاً کامل‌شده از فایل‌های دیگر نگه داشته می‌شوند
    _pendingStart = null;
    _trimmedFile = null;
    _pos = Duration.zero;
    if (_isVideo) {
      await _openVideoFile(path);
      if (play) await _videoController?.play();
    } else {
      await _player.stop();
      await _player.setSource(DeviceFileSource(path));
      if (play) await _player.resume();
    }
    if (mounted) setState(() {});
  }

  // رفتن به فایل بعدی؛ شروع از ابتدای آن
  Future<void> _goNext({bool? play}) async {
    if (!_hasNext || _advancing) return;
    _advancing = true;
    try {
      final shouldPlay = play ?? _isPlaying;
      _qIndex++;
      await _loadFile(_queue[_qIndex], play: shouldPlay);
      _snack('فایل ${_qIndex + 1} از ${_queue.length}');
    } catch (_) {
      _snack('خطا در باز کردن فایل بعدی');
    } finally {
      _advancing = false;
    }
  }

  Future<void> _open() async {
    final picked = await pickMedia(context, video: _isVideo);
    if (picked.isEmpty) return;
    _queue = picked.map((e) => e.path).toList();
    _qIndex = 0;
    try {
      await _loadFile(_queue.first);
    } catch (e) {
      _snack('خطا در باز کردن فایل');
      return;
    }
    if (_queue.length > 1) _snack('${_queue.length} فایل انتخاب شد');
  }

  Future<void> _togglePlay() async {
    if (_isVideo) {
      final controller = _videoController;
      if (controller == null) return;
      if (controller.value.isPlaying) {
        await controller.pause();
      } else {
        await controller.play();
      }
    } else {
      if (_player.state == PlayerState.playing) {
        await _player.pause();
      } else if (_player.state == PlayerState.paused) {
        await _player.resume();
      } else if (_file != null) {
        await _player.play(DeviceFileSource(_file!), position: _pos);
      }
    }
    if (mounted) setState(() {});
  }

  Future<void> _seek(double seconds) async {
    final d = _pos + Duration(milliseconds: (seconds * 1000).round());
    final target = d < Duration.zero ? Duration.zero : d;
    if (_isVideo) {
      await _videoController?.seekTo(target);
    } else {
      await _player.seek(target);
    }
  }

  Duration get _totalSelected => _selections.fold(
      Duration.zero, (sum, seg) => sum + (seg.$3 - seg.$2));

  // هر بار فشردن این کلید یک نقطه ثبت می‌کند؛ اولین بار شروع یک قطعه
  // و بار دوم پایان همان قطعه است. با این کار می‌توان چند قطعه‌ی
  // جدا از هم، حتی از چند فایل مختلف، انتخاب کرد
  void _markSelection() {
    if (_file == null) return;
    setState(() {
      if (_pendingStart == null) {
        _pendingStart = _pos;
      } else {
        final start = _pendingStart!;
        final end = _pos;
        if (end > start) {
          _selections.add((_file!, start, end));
        }
        _pendingStart = null;
      }
      _trimmedFile = null;
    });
  }

  // این متن فقط برای صفحه‌خوان استفاده می‌شود، نه به عنوان متن روی دکمه
  String _selectionButtonLabel() {
    if (_pendingStart == null) {
      return _selections.isEmpty
          ? 'علامت‌گذاری شروع انتخاب'
          : 'علامت‌گذاری شروع قطعه‌ی بعدی';
    }
    return 'علامت‌گذاری پایان این قطعه';
  }

  // نماد کوچک روی دکمه‌ی انتخاب، به‌جای متن طولانی
  IconData _selectionButtonIcon() {
    return _pendingStart == null ? Icons.fiber_manual_record : Icons.stop;
  }

  Future<void> _trim() async {
    if (_selections.isEmpty) return;
    setState(() => _isBusy = true);
    try {
      final tempDir = await getTemporaryDirectory();
      final ts = DateTime.now().millisecondsSinceEpoch;

      // قدم اول: هر قطعه‌ی انتخاب‌شده را از فایل خودش جداگانه برش می‌دهیم
      final segmentPaths = <String>[];
      for (var i = 0; i < _selections.length; i++) {
        final seg = _selections[i];
        final segFile = seg.$1;
        final startSec = seg.$2.inMilliseconds / 1000.0;
        final durSec = (seg.$3 - seg.$2).inMilliseconds / 1000.0;
        final ext = segFile.split('.').last;
        final segPath = '${tempDir.path}/seg_${ts}_$i.$ext';
        final cmd =
            '-y -ss $startSec -i "$segFile" -t $durSec -c copy "$segPath"';
        final session = await FFmpegKit.execute(cmd);
        if (!ReturnCode.isSuccess(await session.getReturnCode())) {
          throw Exception('segment $i failed');
        }
        segmentPaths.add(segPath);
      }

      // قدم دوم: اگر بیش از یک قطعه بود، همه را پشت سر هم می‌چسبانیم
      // این فرض می‌کند فایل‌های ورودی همگی با تنظیمات یکسان (خروجی همین برنامه) ضبط شده‌اند
      final outExt = _selections.first.$1.split('.').last;
      String outPath;
      if (segmentPaths.length == 1) {
        outPath = segmentPaths.first;
      } else {
        final listFile = File('${tempDir.path}/concat_$ts.txt');
        final listContent =
            segmentPaths.map((p) => "file '$p'").join('\n');
        await listFile.writeAsString(listContent);
        outPath = '${tempDir.path}/trim_$ts.$outExt';
        final concatCmd = '-y -f concat -safe 0 -i "${listFile.path}" '
            '-c copy "$outPath"';
        final session = await FFmpegKit.execute(concatCmd);
        if (!ReturnCode.isSuccess(await session.getReturnCode())) {
          throw Exception('concat failed');
        }
      }

      setState(() {
        _trimmedFile = outPath;
        _isBusy = false;
      });
      _snack('برش انجام شد. حالا می‌توانید ذخیره کنید');
    } catch (e) {
      setState(() => _isBusy = false);
      _snack('برش انجام نشد. لطفاً دوباره تلاش کنید');
    }
  }

  Future<void> _save() async {
    if (_trimmedFile == null) return;
    final ext = _trimmedFile!.split('.').last;
    final defaultBase = 'cut_${DateTime.now().millisecondsSinceEpoch}';
    final controller = TextEditingController(text: defaultBase);
    final chosenBase = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        return AlertDialog(
          title: const Text('نام فایل برای ذخیره'),
          content: TextField(
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(
              labelText: 'نام فایل',
              helperText: 'پسوند فایل (.${ext}) خودکار اضافه می‌شود و ثابت است',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('انصراف'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, controller.text.trim()),
              child: const Text('ذخیره'),
            ),
          ],
        );
      },
    );
    if (chosenBase == null || chosenBase.isEmpty) return;
    final chosen = '$chosenBase.$ext';

    final granted = await Permission.manageExternalStorage.request();
    if (!granted.isGranted) {
      _snack('دسترسی به حافظه داده نشد');
      return;
    }
    try {
      // همان پوشه‌ای که تب ضبط استفاده می‌کند، تا هر دو تب یک پوشه ببینند
      final folder = Directory('/storage/emulated/0/acc-rec');
      if (!await folder.exists()) {
        await folder.create(recursive: true);
      }
      final destPath = '${folder.path}/$chosen';
      await File(_trimmedFile!).copy(destPath);
      setState(() {
        _trimmedFile = null;
        _pendingStart = null;
        _selections.clear();
      });
      _snack('در پوشه acc-rec ذخیره شد: $chosen');
    } catch (e) {
      _snack('خطا در ذخیره فایل');
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final canTrim = _selections.isNotEmpty && !_isBusy;
    final canSave = _trimmedFile != null && !_isBusy;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              MergeSemantics(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Radio<bool>(
                      value: false,
                      groupValue: _isVideo,
                      onChanged: _modeLocked
                          ? null
                          : (v) => _switchMode(v ?? false),
                    ),
                    const Text('صدا'),
                  ],
                ),
              ),
              const SizedBox(width: 24),
              MergeSemantics(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Radio<bool>(
                      value: true,
                      groupValue: _isVideo,
                      onChanged:
                          _modeLocked ? null : (v) => _switchMode(v ?? true),
                    ),
                    const Text('تصویر'),
                  ],
                ),
              ),
            ],
          ),
          if (_modeLocked)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Semantics(
                label:
                    'برای تعویض صدا و تصویر، ابتدا قطعه‌های انتخاب‌شده را برش بزنید و ذخیره کنید، یا با پاک کردن آن‌ها انصراف دهید',
                child: ExcludeSemantics(
                  child: Text(
                    'تا برش و ذخیره یا پاک کردن قطعه‌ها، نوع فایل قابل تغییر نیست',
                    style: Theme.of(context).textTheme.bodySmall,
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
          const SizedBox(height: 8),
          // در حالت تصویر، پیش‌نمایش ویدیو این‌جا نشان داده می‌شود
          // در حالت صدا یا وقتی هنوز فایلی باز نشده، این بخش خالی می‌ماند
          Expanded(
            child: Center(
              child: (_isVideo &&
                      _videoController != null &&
                      _videoController!.value.isInitialized)
                  ? AspectRatio(
                      aspectRatio: _videoController!.value.aspectRatio,
                      child: ExcludeSemantics(
                        child: VideoPlayer(_videoController!),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
          if (_isBusy)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Text('در حال برش…'),
            ),
          // وضعیت پخش، انتخاب، و گام؛ سه قسمت جدا از هم در یک ردیف
          // تا صفحه‌خوان بتواند هرکدام را جداگانه بخواند، نه یک‌جا
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              Semantics(
                label:
                    'موقعیت پخش: ${_pos.inSeconds} ثانیه از ${_len.inSeconds} ثانیه',
                child: ExcludeSemantics(
                  child: Text(
                    '${_pos.inSeconds} / ${_len.inSeconds} ثانیه',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ),
              ),
              Semantics(
                label: _pendingStart != null
                    ? 'شروع قطعه‌ی جاری در ${_pendingStart!.inSeconds} ثانیه، ${_selections.length} قطعه تمام‌شده'
                    : (_selections.isEmpty
                        ? 'هنوز چیزی انتخاب نشده'
                        : '${_selections.length} قطعه انتخاب‌شده، مجموع ${_totalSelected.inSeconds} ثانیه'),
                child: ExcludeSemantics(
                  child: Text(
                    _pendingStart != null
                        ? 'شروع: ${_pendingStart!.inSeconds} ث'
                        : (_selections.isEmpty
                            ? 'بدون انتخاب'
                            : '${_selections.length} قطعه، ${_totalSelected.inSeconds} ث'),
                  ),
                ),
              ),
              SizedBox(
                width: 70,
                height: 56,
                child: TextField(
                  controller: _stepController,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  textAlign: TextAlign.center,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'گام',
                    helperText: 'ثانیه',
                    isDense: true,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // کلیدهای کنترل پخش همیشه به ترتیب چپ به راست ثابت می‌مانند
          // تا با روال معمول پخش‌کننده‌های رسانه هماهنگ باشند و برعکس نشوند
          Directionality(
            textDirection: TextDirection.ltr,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  icon: const Icon(Icons.skip_previous),
                  tooltip: 'پرش به ابتدا',
                  onPressed: _file == null
                      ? null
                      : () => _seek(-_pos.inSeconds.toDouble()),
                ),
                IconButton(
                  icon: const Icon(Icons.replay_5),
                  tooltip: '${_stepSeconds.toStringAsFixed(1)} ثانیه عقب',
                  onPressed: _file == null ? null : () => _seek(-_stepSeconds),
                ),
                IconButton(
                  iconSize: 40,
                  icon: Icon(
                      _isPlaying ? Icons.pause_circle : Icons.play_circle),
                  tooltip: _isPlaying ? 'توقف پخش' : 'شروع پخش',
                  onPressed: _file == null ? null : _togglePlay,
                ),
                IconButton(
                  icon: const Icon(Icons.forward_5),
                  tooltip: '${_stepSeconds.toStringAsFixed(1)} ثانیه جلو',
                  onPressed: _file == null ? null : () => _seek(_stepSeconds),
                ),
                IconButton(
                  icon: const Icon(Icons.skip_next),
                  tooltip: 'پرش به انتها',
                  onPressed: _file == null
                      ? null
                      : () => _seek((_len - _pos).inSeconds.toDouble()),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              Semantics(
                label: 'انتخاب فایل برای ویرایش',
                button: true,
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.folder_open),
                  label: const Text('انتخاب فایل'),
                  onPressed: _open,
                ),
              ),
              Semantics(
                label: _selectionButtonLabel(),
                button: true,
                child: IconButton(
                  icon: Icon(_selectionButtonIcon()),
                  tooltip: _selectionButtonLabel(),
                  onPressed: _file == null ? null : _markSelection,
                ),
              ),
              Semantics(
                label: 'برش بخش انتخاب‌شده',
                button: true,
                child: FilledButton.icon(
                  icon: const Icon(Icons.content_cut),
                  label: const Text('برش'),
                  onPressed: canTrim ? _trim : null,
                ),
              ),
              Semantics(
                label: _hasNext
                    ? 'رفتن به فایل بعدی، فایل ${_qIndex + 1} از ${_queue.length}'
                    : 'فایل بعدی وجود ندارد',
                button: true,
                child: IconButton(
                  icon: const Icon(Icons.playlist_play),
                  tooltip: 'فایل بعدی',
                  onPressed: (_hasNext && !_isBusy) ? () => _goNext() : null,
                ),
              ),
              Semantics(
                label: 'ذخیره فایل ویرایش‌شده',
                button: true,
                child: FilledButton.icon(
                  icon: const Icon(Icons.save),
                  label: const Text('ذخیره'),
                  onPressed: canSave ? _save : null,
                ),
              ),
              Semantics(
                label: 'انصراف و پاک کردن انتخاب‌ها',
                button: true,
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.close),
                  label: const Text('انصراف'),
                  onPressed: _file == null ? null : _cancelEdit,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}


/// برگه تبدیل: صدا، ویدیو، ویدیو به صدا
class ConvertTab extends StatefulWidget {
  const ConvertTab({super.key});

  @override
  State<ConvertTab> createState() => _ConvertTabState();
}

class _ConvOption {
  final String title;
  final String ext;
  final String args; // آرگومان‌های رمزگذاری ffmpeg
  final double Function(double durSec, int srcBytes) estimate;
  final bool translate; // ترجمه به انگلیسی با هوش مصنوعی
  const _ConvOption(this.title, this.ext, this.args, this.estimate,
      {this.translate = false});
}

class _ConvertTabState extends State<ConvertTab> {
  int _mode = 0; // 0 صدا، 1 ویدیو، 2 ویدیو به صدا
  List<PickedMedia> _items = [];
  String? _path;
  String? _name;
  int _size = 0;
  double _dur = 0;
  int? _selected;
  bool _busy = false;

  static final List<_ConvOption> _audioOpts = [
    _ConvOption('کمترین سایز (mp3، تک‌کاناله)', 'mp3',
        '-vn -c:a libmp3lame -b:a 48k -ac 1', (d, s) => d * 6000),
    _ConvOption('متعادل (mp3)', 'mp3', '-vn -c:a libmp3lame -b:a 96k',
        (d, s) => d * 12000),
    _ConvOption('کیفیت بالا (mp3)', 'mp3', '-vn -c:a libmp3lame -b:a 192k',
        (d, s) => d * 24000),
    _ConvOption('ترجمه به انگلیسی با هوش مصنوعی (mp3)', 'mp3',
        '-vn -c:a libmp3lame -b:a 96k', (d, s) => d * 12000,
        translate: true),
  ];

  static final List<_ConvOption> _videoOpts = [
    _ConvOption(
        'کمترین سایز (mp4، وضوح کمتر)',
        'mp4',
        '-c:v libx264 -preset veryfast -crf 32 -vf scale=-2:480 -c:a aac -b:a 64k -ac 1 -movflags +faststart',
        (d, s) => s * 0.12),
    _ConvOption(
        'متعادل (mp4)',
        'mp4',
        '-c:v libx264 -preset veryfast -crf 26 -c:a aac -b:a 96k -movflags +faststart',
        (d, s) => s * 0.3),
    _ConvOption(
        'کیفیت بالا (mp4)',
        'mp4',
        '-c:v libx264 -preset veryfast -crf 21 -c:a aac -b:a 160k -movflags +faststart',
        (d, s) => s * 0.55),
    _ConvOption(
        'ترجمه به انگلیسی با هوش مصنوعی (mp4، صدای ترجمه‌شده)',
        'mp4',
        '',
        (d, s) => s * 0.4,
        translate: true),
  ];

  List<_ConvOption> get _opts => _mode == 1 ? _videoOpts : _audioOpts;

  bool hasUnsavedWork() => _busy;

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  void _setMode(int m) {
    if (_busy || m == _mode) return;
    setState(() {
      _mode = m;
      _items = [];
      _path = null;
      _name = null;
      _size = 0;
      _dur = 0;
      _selected = null;
    });
  }

  String _fmtSize(num bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} مگابایت';
    }
    if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(0)} کیلوبایت';
    return '${bytes.toInt()} بایت';
  }

  Future<void> _pick() async {
    final picked = await pickMedia(context, video: _mode != 0);
    if (picked.isEmpty) return;
    setState(() => _busy = true);
    double dur = 0;
    var size = 0;
    for (final it in picked) {
      try {
        final session = await FFprobeKit.getMediaInformation(it.path);
        final info = session.getMediaInformation();
        dur += double.tryParse(info?.getDuration() ?? '') ?? 0;
      } catch (_) {}
      try {
        size += await File(it.path).length();
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _items = picked;
      _path = picked.first.path;
      _name = picked.first.name;
      _size = size;
      _dur = dur;
      _selected = null;
    });
    if (picked.length > 1) _snack('${picked.length} فایل انتخاب شد');
  }

  String _baseName([String? name]) {
    final n = name ?? _name ?? 'converted';
    final i = n.lastIndexOf('.');
    return i > 0 ? n.substring(0, i) : n;
  }

  String _typeName() {
    final n = _name ?? '';
    final i = n.lastIndexOf('.');
    return i >= 0 ? n.substring(i + 1).toUpperCase() : 'نامشخص';
  }

  // پوشه مقصد هر فایل: اگر از داخل یک پوشه انتخاب شده باشد، در acc-rec
  // پوشه‌ای با همان نام ساخته می‌شود
  Future<Directory> _destDir(PickedMedia it) async {
    final f = Directory(it.folder == null
        ? '/storage/emulated/0/acc-rec'
        : '/storage/emulated/0/acc-rec/${it.folder}');
    if (!await f.exists()) await f.create(recursive: true);
    return f;
  }

  Future<void> _convert() async {
    if (_items.isEmpty || _selected == null || _busy) return;
    final opt = _opts[_selected!];
    AiSettings? settings;
    if (opt.translate) {
      settings = await AiSettings.load();
      if (settings.apiKey.isEmpty) {
        _snack('ابتدا در تنظیمات کلید API را وارد کنید');
        return;
      }
    }
    final granted = await Permission.manageExternalStorage.request();
    if (!granted.isGranted) {
      _snack('دسترسی به حافظه داده نشد');
      return;
    }
    setState(() => _busy = true);
    if (opt.translate) {
      _snack('ترجمه شروع شد. ممکن است چند دقیقه طول بکشد');
    }
    var ok = 0;
    var fail = 0;
    String lastName = '';
    for (final it in _items) {
      try {
        lastName = opt.translate
            ? await _translateOne(it, settings!, _mode == 1)
            : await _convertOne(it, opt);
        ok++;
      } catch (e) {
        fail++;
        ErrorLog.add(opt.translate ? 'ترجمه' : 'تبدیل', e);
      }
    }
    if (!mounted) return;
    setState(() => _busy = false);
    final what = opt.translate ? 'ترجمه' : 'تبدیل';
    if (_items.length == 1) {
      _snack(ok == 1
          ? '$what انجام شد و در پوشه acc-rec ذخیره شد: $lastName'
          : '$what انجام نشد. از منو، خطاهای اخیر را ببینید');
    } else {
      _snack('$what تمام شد. موفق: $ok، ناموفق: $fail. در پوشه acc-rec ذخیره شد');
    }
  }

  Future<String> _convertOne(PickedMedia it, _ConvOption opt) async {
    final folder = await _destDir(it);
    final base = _baseName(it.name);
    var destPath = '${folder.path}/$base.${opt.ext}';
    var n = 2;
    while (await File(destPath).exists() || destPath == it.path) {
      destPath = '${folder.path}/${base}_$n.${opt.ext}';
      n++;
    }
    final tempDir = await getTemporaryDirectory();
    final tmp =
        '${tempDir.path}/conv_${DateTime.now().millisecondsSinceEpoch}.${opt.ext}';
    final session =
        await FFmpegKit.execute('-y -i "${it.path}" ${opt.args} "$tmp"');
    if (!ReturnCode.isSuccess(await session.getReturnCode())) {
      throw Exception('convert failed');
    }
    await File(tmp).copy(destPath);
    try {
      await File(tmp).delete();
    } catch (_) {}
    return destPath.split('/').last;
  }

  Future<String> _translateOne(
      PickedMedia it, AiSettings settings, bool video) async {
    final tempDir = await getTemporaryDirectory();
    final ts = DateTime.now().millisecondsSinceEpoch;
    // کوچک‌سازی صدا به mp3 تک‌کاناله برای ارسال سریع‌تر
    final tmpMp3 = '${tempDir.path}/tr_$ts.mp3';
    final ff = await FFmpegKit.execute(
        '-y -i "${it.path}" -vn -ac 1 -c:a libmp3lame -b:a 48k "$tmpMp3"');
    if (!ReturnCode.isSuccess(await ff.getReturnCode())) {
      throw Exception('ffmpeg');
    }
    final small = File(tmpMp3);
    final ai = AiService(settings);
    final fa = await ai.transcribe(small);
    if (fa.trim().isEmpty) {
      throw Exception('empty');
    }
    // متن طولانی به تکه‌های حدود ۳۵۰۰ نویسه تقسیم می‌شود
    final parts = _chunk(fa, 3500);
    final buf = StringBuffer();
    for (final p in parts) {
      buf.write(await ai.translateToEnglish(p));
      buf.write(' ');
    }
    final en = buf.toString().trim();
    final folder = await _destDir(it);
    final ext = video ? 'mp4' : 'mp3';
    final base = _baseName(it.name);
    var destPath = '${folder.path}/${base}_en.$ext';
    var n = 2;
    while (await File(destPath).exists()) {
      destPath = '${folder.path}/${base}_en_$n.$ext';
      n++;
    }
    final speechTmp = '${tempDir.path}/tts_$ts.mp3';
    await ai.speak(en, File(speechTmp));
    if (video) {
      // ویدیو اصلی با تصویر دست‌نخورده و صدای ترجمه‌شده جایگزین می‌شود
      final muxTmp = '${tempDir.path}/mux_$ts.mp4';
      final mux = await FFmpegKit.execute(
          '-y -i "${it.path}" -i "$speechTmp" -map 0:v:0 -map 1:a:0 '
          '-c:v copy -c:a aac -b:a 96k -shortest -movflags +faststart "$muxTmp"');
      if (!ReturnCode.isSuccess(await mux.getReturnCode())) {
        throw Exception('mux');
      }
      await File(muxTmp).copy(destPath);
      try {
        await File(muxTmp).delete();
      } catch (_) {}
    } else {
      await File(speechTmp).copy(destPath);
    }
    try {
      await File(speechTmp).delete();
      await small.delete();
    } catch (_) {}
    return destPath.split('/').last;
  }

  List<String> _chunk(String text, int size) {
    final out = <String>[];
    var rest = text;
    while (rest.length > size) {
      var cut = rest.lastIndexOf(' ', size);
      if (cut <= 0) cut = size;
      out.add(rest.substring(0, cut));
      rest = rest.substring(cut).trimLeft();
    }
    if (rest.isNotEmpty) out.add(rest);
    return out;
  }

  Widget _radio(int value, String label) {
    return MergeSemantics(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Radio<int>(
            value: value,
            groupValue: _mode,
            onChanged: _busy ? null : (v) => _setMode(v ?? 0),
          ),
          Text(label),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 12,
            children: [
              _radio(0, 'صدا'),
              _radio(1, 'ویدیو'),
              _radio(2, 'ویدیو به صدا'),
            ],
          ),
          const SizedBox(height: 8),
          if (_path != null)
            Semantics(
              container: true,
              label:
                  _items.length > 1
                      ? '${_items.length} فایل انتخاب شده، مجموع اندازه: ${_fmtSize(_size)}'
                      : 'نام فایل: $_name، نوع: ${_typeName()}، اندازه: ${_fmtSize(_size)}',
              child: ExcludeSemantics(
                child: Text(
                  _items.length > 1
                      ? '${_items.length} فایل | ${_fmtSize(_size)}'
                      : '$_name | ${_typeName()} | ${_fmtSize(_size)}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          Expanded(
            child: _path == null
                ? const Center(child: Text('فایلی انتخاب نشده است'))
                : ListView(
                    children: [
                      const SizedBox(height: 8),
                      Semantics(
                        header: true,
                        child: const Text('تبدیل‌های مجاز'),
                      ),
                      for (var i = 0; i < _opts.length; i++)
                        RadioListTile<int>(
                          value: i,
                          groupValue: _selected,
                          onChanged:
                              _busy ? null : (v) => setState(() => _selected = v),
                          title: Text(_opts[i].title),
                          subtitle: Text(_dur > 0 || _mode == 1
                              ? 'اندازه تقریبی خروجی: ${_fmtSize(_opts[i].estimate(_dur, _size))}'
                              : 'اندازه خروجی نامشخص'),
                        ),
                    ],
                  ),
          ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Text('در حال تبدیل…'),
            ),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : _pick,
                  child: const Text('انتخاب فایل'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed:
                      (_items.isNotEmpty && _selected != null && !_busy)
                          ? _convert
                          : null,
                  child: const Text('انجام شود'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
