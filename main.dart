import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import 'package:wechat_assets_picker/wechat_assets_picker.dart';

// ───────────────────────── بيانات ─────────────────────────

const iconChoices = <IconData>[
  Icons.visibility,
  Icons.favorite,
  Icons.star,
  Icons.thumb_up,
  Icons.bookmark,
  Icons.flag,
  Icons.local_fire_department,
  Icons.emoji_emotions,
];

class Counter {
  String id, name;
  int icon;
  bool auto; // true = تُحسب تلقائياً عند الفتح
  Counter(this.id, this.name, this.icon, this.auto);
  Map<String, dynamic> toJson() =>
      {'id': id, 'name': name, 'icon': icon, 'auto': auto};
  factory Counter.fromJson(Map j) =>
      Counter(j['id'], j['name'], j['icon'], j['auto']);
}

class Item {
  String id, name, file;
  bool video;
  int added;
  List<List<dynamic>> ev; // [counterId, timestampMs]
  Item({
    required this.id,
    required this.name,
    required this.file,
    required this.video,
    required this.added,
    required this.ev,
  });
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'file': file,
        'video': video,
        'added': added,
        'ev': ev,
      };
  factory Item.fromJson(Map j) => Item(
        id: j['id'],
        name: j['name'],
        file: j['file'],
        video: j['video'],
        added: j['added'],
        ev: (j['ev'] as List).map((e) => List<dynamic>.from(e)).toList(),
      );
}

class Store extends ChangeNotifier {
  static final i = Store._();
  Store._();

  late Directory dir;
  List<Item> items = [];
  List<Counter> counters = [];

  File get _db => File('${dir.path}/db.json');
  String path(String f) => '${dir.path}/$f';

  Future<void> load() async {
    final base = await getApplicationDocumentsDirectory(); // مخزن خاص بالتطبيق
    dir = Directory('${base.path}/vault')..createSync(recursive: true);
    if (_db.existsSync()) {
      final j = jsonDecode(_db.readAsStringSync());
      items = (j['items'] as List).map((e) => Item.fromJson(e)).toList();
      counters =
          (j['counters'] as List).map((e) => Counter.fromJson(e)).toList();
    }
    if (counters.isEmpty) counters = [Counter('views', 'مشاهدات', 0, true)];
  }

  void save() {
    _db.writeAsStringSync(jsonEncode({
      'items': items.map((e) => e.toJson()).toList(),
      'counters': counters.map((e) => e.toJson()).toList(),
    }));
    notifyListeners();
  }

  void log(Item it, String cid) {
    it.ev.add([cid, DateTime.now().millisecondsSinceEpoch]);
    save();
  }

  int count(String cid, DateTime from, [Item? only]) {
    final ms = from.millisecondsSinceEpoch;
    var n = 0;
    for (final it in (only == null ? items : [only])) {
      for (final e in it.ev) {
        if (e[0] == cid && e[1] >= ms) n++;
      }
    }
    return n;
  }

  /// حذف نهائي من التطبيق
  void drop(Item it) {
    for (final n in [it.file, '${it.id}_t.jpg']) {
      final f = File(path(n));
      if (f.existsSync()) f.deleteSync();
    }
    items.removeWhere((e) => e.id == it.id);
    save();
  }
}

// عند فتح نوافذ النظام (الصلاحيات / تأكيد الحذف) لا نقفل التطبيق
bool skipLock = false;
void graceOff() =>
    Future.delayed(const Duration(seconds: 1), () => skipLock = false);

// ───────────────────────── التطبيق + القفل ─────────────────────────

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const App());
}

class App extends StatefulWidget {
  const App({super.key});
  @override
  State<App> createState() => _AppState();
}

class _AppState extends State<App> with WidgetsBindingObserver {
  bool ready = false, locked = true;
  String? hash;
  SharedPreferences? sp;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  Future<void> _init() async {
    await Store.i.load();
    sp = await SharedPreferences.getInstance();
    hash = sp!.getString('pin');
    setState(() => ready = true);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && !skipLock && hash != null) {
      setState(() => locked = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'الخزنة',
      theme: ThemeData(
        colorSchemeSeed: Colors.indigo,
        useMaterial3: true,
        brightness: Brightness.dark,
      ),
      builder: (ctx, child) => Directionality(
        textDirection: TextDirection.rtl,
        child: Stack(fit: StackFit.expand, children: [
          child ?? const SizedBox(),
          if (ready && locked)
            Positioned.fill(
              child: LockPage(
                hash: hash,
                onSetup: (h) {
                  sp!.setString('pin', h);
                  setState(() {
                    hash = h;
                    locked = false;
                  });
                },
                onUnlock: () => setState(() => locked = false),
              ),
            ),
        ]),
      ),
      home: ready ? const HomePage() : const Scaffold(),
    );
  }
}

class LockPage extends StatefulWidget {
  final String? hash;
  final void Function(String) onSetup;
  final VoidCallback onUnlock;
  const LockPage(
      {super.key,
      required this.hash,
      required this.onSetup,
      required this.onUnlock});
  @override
  State<LockPage> createState() => _LockPageState();
}

class _LockPageState extends State<LockPage> {
  String cur = '', first = '', msg = '';
  bool get setup => widget.hash == null;

  String h(String p) => sha256.convert(utf8.encode('vault_salt_$p')).toString();

  void tap(String d) {
    if (cur.length >= 4) return;
    setState(() => cur += d);
    if (cur.length == 4) Future.delayed(const Duration(milliseconds: 150), done);
  }

  void done() {
    if (!mounted) return;
    if (setup) {
      if (first.isEmpty) {
        setState(() {
          first = cur;
          cur = '';
          msg = '';
        });
      } else if (first == cur) {
        widget.onSetup(h(cur));
      } else {
        setState(() {
          first = '';
          cur = '';
          msg = 'الرمزان غير متطابقين، ابدأ من جديد';
        });
      }
    } else {
      if (h(cur) == widget.hash) {
        widget.onUnlock();
      } else {
        setState(() {
          cur = '';
          msg = 'رمز خاطئ';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = !setup
        ? 'أدخل رمز PIN'
        : (first.isEmpty ? 'أنشئ رمز PIN (4 أرقام)' : 'أعد إدخال الرمز للتأكيد');
    Widget key(String d) => SizedBox(
          width: 80,
          height: 70,
          child: TextButton(
            onPressed: () => tap(d),
            child: Text(d, style: const TextStyle(fontSize: 28)),
          ),
        );
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.lock, size: 48),
            const SizedBox(height: 16),
            Text(title, style: const TextStyle(fontSize: 20)),
            const SizedBox(height: 20),
            Row(mainAxisSize: MainAxisSize.min, children: [
              for (var i = 0; i < 4; i++)
                Container(
                  margin: const EdgeInsets.all(8),
                  width: 16,
                  height: 16,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: i < cur.length ? Colors.white : Colors.white24,
                  ),
                ),
            ]),
            SizedBox(
              height: 32,
              child: Text(msg,
                  style: const TextStyle(color: Colors.orangeAccent)),
            ),
            for (final r in [
              ['1', '2', '3'],
              ['4', '5', '6'],
              ['7', '8', '9'],
            ])
              Row(mainAxisSize: MainAxisSize.min, children: [
                for (final d in r) key(d),
              ]),
            Row(mainAxisSize: MainAxisSize.min, children: [
              const SizedBox(width: 80),
              key('0'),
              SizedBox(
                width: 80,
                height: 70,
                child: IconButton(
                  icon: const Icon(Icons.backspace_outlined),
                  onPressed: () => setState(() {
                    if (cur.isNotEmpty) cur = cur.substring(0, cur.length - 1);
                  }),
                ),
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}

// ───────────────────────── الشاشة الرئيسية ─────────────────────────

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final s = Store.i;
  final ctl = TextEditingController();
  final sel = <String>{};
  String q = '';
  bool searching = false;
  int filter = 0; // 0 الكل، 1 صور، 2 فيديو

  List<Item> get shown => s.items
      .where((e) =>
          (filter == 0 || (filter == 1 && !e.video) || (filter == 2 && e.video)) &&
          e.name.toLowerCase().contains(q.toLowerCase()))
      .toList()
      .reversed
      .toList();

  void msg(String t) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

  Future<bool> ask(String t) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(t),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('إلغاء')),
            FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('تأكيد')),
          ],
        ),
      ) ??
      false;

  void toggle(Item it) => setState(() {
        if (!sel.remove(it.id)) sel.add(it.id);
      });

  // ── إضافة: نسخ للتطبيق ثم حذف الأصل من المعرض ──
  Future<void> add() async {
    skipLock = true;
    var dlg = false;
    try {
      final assets = await AssetPicker.pickAssets(
        context,
        pickerConfig: const AssetPickerConfig(maxAssets: 100),
      );
      if (assets == null || assets.isEmpty || !mounted) return;
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => const Center(child: CircularProgressIndicator()),
      );
      dlg = true;
      final done = <String>[];
      for (final a in assets) {
        final f = await a.originFile;
        if (f == null) continue;
        final id = DateTime.now().microsecondsSinceEpoch.toString();
        final isV = a.type == AssetType.video;
        final dot = f.path.lastIndexOf('.');
        final ext = dot > f.path.lastIndexOf('/')
            ? f.path.substring(dot)
            : (isV ? '.mp4' : '.jpg');
        await f.copy(s.path('$id$ext'));
        final th = await a.thumbnailDataWithSize(const ThumbnailSize(400, 400));
        if (th != null) await File(s.path('${id}_t.jpg')).writeAsBytes(th);
        var t = await a.titleAsync;
        if (t.contains('.')) t = t.substring(0, t.lastIndexOf('.'));
        s.items.add(Item(
          id: id,
          name: t.isEmpty ? 'بدون اسم' : t,
          file: '$id$ext',
          video: isV,
          added: DateTime.now().millisecondsSinceEpoch,
          ev: [],
        ));
        done.add(a.id);
      }
      s.save();
      if (dlg && mounted) {
        Navigator.pop(context);
        dlg = false;
      }
      if (done.isNotEmpty) {
        final del = await PhotoManager.editor.deleteWithIds(done);
        if (del.length < done.length && mounted) {
          msg('بعض الملفات لم تُحذف من المعرض (رفضت التأكيد)');
        }
      }
    } catch (e) {
      if (mounted) msg('حدث خطأ: $e');
    } finally {
      if (dlg && mounted) Navigator.pop(context);
      graceOff();
    }
  }

  // ── تعديل الاسم ──
  Future<void> rename(Item it) async {
    final c = TextEditingController(text: it.name);
    final r = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تعديل الاسم'),
        content: TextField(controller: c, autofocus: true),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, c.text.trim()),
              child: const Text('حفظ')),
        ],
      ),
    );
    if (r != null && r.isNotEmpty) {
      it.name = r;
      s.save();
    }
    setState(sel.clear);
  }

  // ── استرجاع إلى المعرض ──
  Future<void> restore(List<Item> list) async {
    if (!await ask('استرجاع ${list.length} عنصر إلى المعرض؟')) return;
    skipLock = true;
    try {
      await PhotoManager.requestPermissionExtend();
      for (final it in list) {
        final f = File(s.path(it.file));
        final title = '${it.name}${it.file.substring(it.file.lastIndexOf('.'))}';
        if (it.video) {
          await PhotoManager.editor.saveVideo(f, title: title);
        } else {
          await PhotoManager.editor.saveImageWithPath(f.path, title: title);
        }
        s.drop(it);
      }
    } catch (e) {
      if (mounted) msg('تعذّر الاسترجاع: $e');
    } finally {
      graceOff();
    }
    if (mounted) setState(sel.clear);
  }

  // ── حذف نهائي ──
  Future<void> remove(List<Item> list) async {
    if (!await ask('حذف ${list.length} عنصر نهائياً؟ لا يمكن التراجع')) return;
    for (final it in list) {
      s.drop(it);
    }
    if (mounted) setState(sel.clear);
  }

  // ── فتح عنصر ──
  Future<void> open(Item it) async {
    for (final c in s.counters.where((c) => c.auto)) {
      s.log(it, c.id);
    }
    await Navigator.push(
        context, MaterialPageRoute(builder: (_) => ViewerPage(it)));
    if (!mounted) return;
    await showCounters(it);
  }

  // الأيقونات التي تظهر بعد الخروج
  Future<void> showCounters(Item it) async {
    final list = s.counters.where((c) => !c.auto).toList();
    if (list.isEmpty) return;
    await showModalBottomSheet(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (ctx, st) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(it.name, style: const TextStyle(fontSize: 16)),
              const SizedBox(height: 12),
              Wrap(spacing: 12, runSpacing: 12, children: [
                for (final c in list)
                  InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () {
                      s.log(it, c.id);
                      st(() {});
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Column(children: [
                        Icon(iconChoices[c.icon], size: 32),
                        Text(c.name),
                        Text('${s.count(c.id, DateTime(2000), it)}',
                            style:
                                const TextStyle(fontWeight: FontWeight.bold)),
                      ]),
                    ),
                  ),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  Widget tile(Item it) {
    final on = sel.contains(it.id);
    return GestureDetector(
      onTap: () => sel.isNotEmpty ? toggle(it) : open(it),
      onLongPress: () => toggle(it),
      child: Stack(fit: StackFit.expand, children: [
        Image.file(
          File(s.path('${it.id}_t.jpg')),
          fit: BoxFit.cover,
          cacheWidth: 300,
          errorBuilder: (_, __, ___) => const Icon(Icons.broken_image),
        ),
        if (it.video)
          const Center(
              child: Icon(Icons.play_circle_fill,
                  color: Colors.white70, size: 36)),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            color: Colors.black54,
            padding: const EdgeInsets.all(3),
            child: Text(it.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11, color: Colors.white)),
          ),
        ),
        if (on)
          Container(
            color: Colors.blue.withAlpha(110),
            child: const Icon(Icons.check_circle, color: Colors.white),
          ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) {
        final list = shown;
        final selecting = sel.isNotEmpty;
        final chosen = s.items.where((e) => sel.contains(e.id)).toList();
        return PopScope(
          canPop: !(selecting || searching),
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            setState(() {
              if (sel.isNotEmpty) {
                sel.clear();
              } else {
                searching = false;
                q = '';
                ctl.clear();
              }
            });
          },
          child: Scaffold(
            appBar: selecting
                ? AppBar(
                    leading: IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => setState(sel.clear)),
                    title: Text('${sel.length}'),
                    actions: [
                      if (chosen.length == 1) ...[
                        IconButton(
                          icon: const Icon(Icons.edit),
                          tooltip: 'تعديل الاسم',
                          onPressed: () => rename(chosen.first),
                        ),
                        IconButton(
                          icon: const Icon(Icons.bar_chart),
                          tooltip: 'إحصائيات',
                          onPressed: () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                  builder: (_) =>
                                      StatsPage(item: chosen.first))),
                        ),
                      ],
                      IconButton(
                        icon: const Icon(Icons.restore),
                        tooltip: 'استرجاع',
                        onPressed: () => restore(chosen),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_forever),
                        tooltip: 'حذف نهائي',
                        onPressed: () => remove(chosen),
                      ),
                    ],
                  )
                : AppBar(
                    title: searching
                        ? TextField(
                            controller: ctl,
                            autofocus: true,
                            decoration: const InputDecoration(
                                hintText: 'ابحث بالاسم...',
                                border: InputBorder.none),
                            onChanged: (v) => setState(() => q = v),
                          )
                        : const Text('الخزنة'),
                    actions: [
                      IconButton(
                        icon: Icon(searching ? Icons.close : Icons.search),
                        onPressed: () => setState(() {
                          searching = !searching;
                          q = '';
                          ctl.clear();
                        }),
                      ),
                      IconButton(
                        icon: const Icon(Icons.bar_chart),
                        tooltip: 'الإحصائيات',
                        onPressed: () => Navigator.push(
                            context,
                            MaterialPageRoute(
                                builder: (_) => const StatsPage())),
                      ),
                      IconButton(
                        icon: const Icon(Icons.settings),
                        tooltip: 'الإعدادات',
                        onPressed: () => Navigator.push(
                            context,
                            MaterialPageRoute(
                                builder: (_) => const SettingsPage())),
                      ),
                    ],
                  ),
            floatingActionButton: selecting
                ? null
                : FloatingActionButton(
                    onPressed: add, child: const Icon(Icons.add)),
            body: Column(children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(children: [
                  for (final e in ['الكل', 'صور', 'فيديو'].asMap().entries)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: ChoiceChip(
                        label: Text(e.value),
                        selected: filter == e.key,
                        onSelected: (_) => setState(() => filter = e.key),
                      ),
                    ),
                ]),
              ),
              Expanded(
                child: list.isEmpty
                    ? const Center(child: Text('لا توجد عناصر'))
                    : GridView.builder(
                        padding: const EdgeInsets.all(4),
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: 4,
                          crossAxisSpacing: 4,
                        ),
                        itemCount: list.length,
                        itemBuilder: (_, i) => tile(list[i]),
                      ),
              ),
            ]),
          ),
        );
      },
    );
  }
}

// ───────────────────────── العارض (ملء الشاشة) ─────────────────────────

class ViewerPage extends StatefulWidget {
  final Item item;
  const ViewerPage(this.item, {super.key});
  @override
  State<ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends State<ViewerPage> with WidgetsBindingObserver {
  final s = Store.i;
  VideoPlayerController? vc;
  bool ctrls = true, cover = false;
  Item get it => widget.item;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    if (it.video) {
      final c = VideoPlayerController.file(File(s.path(it.file)));
      vc = c;
      c.addListener(() {
        if (mounted) setState(() {});
      });
      c.initialize().then((_) {
        if (!mounted) return;
        final sz = c.value.size;
        SystemChrome.setPreferredOrientations(sz.width > sz.height
            ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
            : [DeviceOrientation.portraitUp]);
        c.play();
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    vc?.dispose();
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) vc?.pause();
  }

  String fmt(Duration d) {
    String t(int n) => n.toString().padLeft(2, '0');
    return '${d.inHours > 0 ? '${d.inHours}:' : ''}${t(d.inMinutes % 60)}:${t(d.inSeconds % 60)}';
  }

  void togglePlay() {
    final c = vc!;
    if (c.value.isPlaying) {
      c.pause();
    } else {
      if (c.value.position >= c.value.duration) c.seekTo(Duration.zero);
      c.play();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = vc;
    final ready = c != null && c.value.isInitialized;
    Widget body;
    if (!it.video) {
      body = SizedBox.expand(
        child: InteractiveViewer(
          maxScale: 5,
          child: Image.file(File(s.path(it.file)), fit: BoxFit.contain),
        ),
      );
    } else if (!ready) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      body = SizedBox.expand(
        child: FittedBox(
          fit: cover ? BoxFit.cover : BoxFit.contain,
          clipBehavior: Clip.hardEdge,
          child: SizedBox(
            width: c.value.size.width,
            height: c.value.size.height,
            child: VideoPlayer(c),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(fit: StackFit.expand, children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => ctrls = !ctrls),
          child: body,
        ),
        if (ctrls)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Container(
              color: Colors.black54,
              child: SafeArea(
                bottom: false,
                child: Row(children: [
                  const BackButton(color: Colors.white),
                  Expanded(
                    child: Text(it.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white)),
                  ),
                  IconButton(
                    icon: const Icon(Icons.bar_chart, color: Colors.white),
                    onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => StatsPage(item: it))),
                  ),
                ]),
              ),
            ),
          ),
        if (ctrls && ready)
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: Container(
              color: Colors.black54,
              child: SafeArea(
                top: false,
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: Row(children: [
                    IconButton(
                      icon: Icon(
                          c.value.isPlaying ? Icons.pause : Icons.play_arrow,
                          color: Colors.white,
                          size: 32),
                      onPressed: togglePlay,
                    ),
                    Text(fmt(c.value.position),
                        style: const TextStyle(color: Colors.white)),
                    Expanded(
                      child: Slider(
                        value: c.value.position.inMilliseconds
                            .clamp(0, c.value.duration.inMilliseconds)
                            .toDouble(),
                        max: c.value.duration.inMilliseconds
                            .clamp(1, 1 << 40)
                            .toDouble(),
                        onChanged: (v) =>
                            c.seekTo(Duration(milliseconds: v.toInt())),
                      ),
                    ),
                    Text(fmt(c.value.duration),
                        style: const TextStyle(color: Colors.white)),
                    IconButton(
                      icon: Icon(cover ? Icons.fit_screen : Icons.fullscreen,
                          color: Colors.white),
                      tooltip: 'ملء الشاشة / أصلي',
                      onPressed: () => setState(() => cover = !cover),
                    ),
                  ]),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

// ───────────────────────── الإحصائيات ─────────────────────────

class StatsPage extends StatelessWidget {
  final Item? item;
  const StatsPage({super.key, this.item});

  @override
  Widget build(BuildContext context) {
    final s = Store.i;
    final n = DateTime.now();
    final periods = <String, DateTime>{
      'اليوم': DateTime(n.year, n.month, n.day),
      'الأسبوع (آخر 7 أيام)': n.subtract(const Duration(days: 7)),
      'الشهر': DateTime(n.year, n.month),
      'السنة': DateTime(n.year),
    };
    return Scaffold(
      appBar: AppBar(title: Text(item?.name ?? 'الإحصائيات')),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        if (item == null)
          Card(
            child: ListTile(
              title: Text(
                  'الصور: ${s.items.where((e) => !e.video).length}    الفيديوهات: ${s.items.where((e) => e.video).length}'),
            ),
          ),
        for (final e in periods.entries)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(e.key,
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 10),
                  if (s.counters.isEmpty) const Text('لا توجد أيقونات'),
                  Wrap(spacing: 24, runSpacing: 10, children: [
                    for (final c in s.counters)
                      Column(children: [
                        Icon(iconChoices[c.icon]),
                        Text('${s.count(c.id, e.value, item)}',
                            style: const TextStyle(
                                fontSize: 18, fontWeight: FontWeight.bold)),
                        Text(c.name, style: const TextStyle(fontSize: 12)),
                      ]),
                  ]),
                ],
              ),
            ),
          ),
      ]),
    );
  }
}

// ───────────────────────── الإعدادات (إضافة الأيقونات) ─────────────────────────

Future<void> addCounter(BuildContext context) async {
  final s = Store.i;
  final name = TextEditingController();
  var icon = 1;
  var auto = false;
  await showDialog(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (ctx, st) => AlertDialog(
        title: const Text('إضافة أيقونة'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: name,
            decoration: const InputDecoration(labelText: 'الاسم (مثل: إعجاب)'),
          ),
          const SizedBox(height: 12),
          Wrap(spacing: 4, children: [
            for (var i = 0; i < iconChoices.length; i++)
              IconButton(
                isSelected: icon == i,
                icon: Icon(iconChoices[i]),
                onPressed: () => st(() => icon = i),
              ),
          ]),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('تُحسب تلقائياً عند الفتح'),
            value: auto,
            onChanged: (v) => st(() => auto = v),
          ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          FilledButton(
            onPressed: () {
              if (name.text.trim().isNotEmpty) {
                s.counters.add(Counter(
                    DateTime.now().millisecondsSinceEpoch.toString(),
                    name.text.trim(),
                    icon,
                    auto));
                s.save();
              }
              Navigator.pop(ctx);
            },
            child: const Text('إضافة'),
          ),
        ],
      ),
    ),
  );
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final s = Store.i;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: const Text('الإعدادات')),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: () => addCounter(context),
          icon: const Icon(Icons.add),
          label: const Text('إضافة أيقونة'),
        ),
        body: ListView(children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
                'الأيقونات اليدوية تظهر بعد الخروج من أي صورة أو فيديو، اضغط عليها أكثر من مرة لزيادة العدد. الأيقونات التلقائية تُحسب عند الفتح.'),
          ),
          for (final c in s.counters)
            ListTile(
              leading: Icon(iconChoices[c.icon]),
              title: Text(c.name),
              subtitle: Text(c.auto ? 'تلقائي عند الفتح' : 'يدوي (تظهر بعد الخروج)'),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                Switch(
                  value: c.auto,
                  onChanged: (v) {
                    c.auto = v;
                    s.save();
                  },
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () {
                    s.counters.remove(c);
                    s.save();
                  },
                ),
              ]),
            ),
          const SizedBox(height: 80),
        ]),
      ),
    );
  }
}
