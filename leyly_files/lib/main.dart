import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:on_audio_query_forked/on_audio_query.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await JustAudioBackground.init(
    androidNotificationChannelId: 'com.example.leyly.audio',
    androidNotificationChannelName: 'Leyly playback',
    androidNotificationOngoing: true,
  );
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarColor: Color(0xFF0C0A14),
    systemNavigationBarIconBrightness: Brightness.light,
  ));
  runApp(const LeylyApp());
}

class LeylyApp extends StatelessWidget {
  const LeylyApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Leyly',
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(useMaterial3: true),
        home: const LeylyPage(),
      );
}

class LeylyPage extends StatefulWidget {
  const LeylyPage({super.key});
  @override
  State<LeylyPage> createState() => _LeylyPageState();
}

class _LeylyPageState extends State<LeylyPage> {
  late final WebViewController _c;
  final _player = AudioPlayer();
  final _query = OnAudioQuery();
  final Map<int, SongModel> _songs = {};
  bool _loaded = false;
  int _artGen = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0xFF0C0A14))
      ..addJavaScriptChannel('LeylyApp', onMessageReceived: (m) => _onMsg(m.message))
      ..loadFlutterAsset('assets/leyly.html');

    _timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!_loaded) return;
      final sec = _player.position.inMilliseconds / 1000.0;
      _js('LeylyNative.onPos($sec,${_player.playing})');
    });
    _player.processingStateStream.listen((s) {
      if (s == ProcessingState.completed) _js('LeylyNative.onEnded()');
    });
  }

  void _js(String code) {
    _c.runJavaScript('try{$code}catch(e){}');
  }

  Future<void> _onMsg(String raw) async {
    final Map<String, dynamic> m = jsonDecode(raw);
    switch (m['cmd']) {
      case 'ready':
        await _scan();
        break;
      case 'arts':
        _sendArts(List<Map<String, dynamic>>.from(m['items'] as List));
        break;
      case 'load':
        await _load(m['id'] as int, m['play'] == true);
        break;
      case 'play':
        _player.play();
        break;
      case 'pause':
        await _player.pause();
        break;
      case 'seek':
        await _player.seek(Duration(milliseconds: ((m['pos'] as num) * 1000).round()));
        break;
      case 'open':
        launchUrl(Uri.parse(m['url'] as String), mode: LaunchMode.externalApplication);
        break;
      case 'pickLrc':
        await _pickLrc();
        break;
    }
  }

  Future<void> _scan() async {
    var st = await Permission.audio.request();
    if (!st.isGranted) st = await Permission.storage.request();
    if (!st.isGranted) {
      _js('LeylyNative.onDenied()');
      return;
    }
    Permission.notification.request(); // so the player notification can show
    final list = await _query.querySongs(
      sortType: SongSortType.TITLE,
      orderType: OrderType.ASC_OR_SMALLER,
      uriType: UriType.EXTERNAL,
      ignoreCase: true,
    );
    _songs.clear();
    final out = <Map<String, dynamic>>[];
    for (final s in list) {
      if (s.isMusic != true || (s.duration ?? 0) < 30000 || s.uri == null) continue;
      _songs[s.id] = s;
      out.add({
        'id': s.id,
        'title': s.title,
        'artist': (s.artist == null || s.artist == '<unknown>') ? 'Unknown' : s.artist,
        'album': (s.album == null || s.album == '<unknown>') ? 'Unknown Album' : s.album,
        'albumId': s.albumId ?? 0,
        'dur': (s.duration ?? 0) / 1000.0,
        'genre': s.genre,
        'added': s.dateAdded,
      });
    }
    _loaded = true;
    _js('LeylyNative.onLibrary(${jsonEncode(out)})');
  }

  Future<void> _sendArts(List<Map<String, dynamic>> items) async {
    final gen = ++_artGen;
    for (final it in items) {
      if (gen != _artGen) return;
      try {
        final bytes = await _query.queryArtwork(
          it['aid'] as int,
          ArtworkType.ALBUM,
          format: ArtworkFormat.JPEG,
          size: 300,
          quality: 75,
        );
        if (bytes != null && bytes.isNotEmpty) {
          _js('LeylyNative.onArt(${jsonEncode(it['key'])},${jsonEncode('data:image/jpeg;base64,${base64Encode(bytes)}')})');
        }
      } catch (_) {}
    }
  }

  Future<void> _load(int id, bool play) async {
    final s = _songs[id];
    if (s == null) return;
    try {
      await _player.setAudioSource(AudioSource.uri(
        Uri.parse(s.uri!),
        tag: MediaItem(id: '${s.id}', title: s.title, artist: s.artist, album: s.album),
      ));
      if (play) {
        _player.play();
      }
    } catch (e) {
      _js('toast("Could not play this file")');
    }
  }

  Future<void> _pickLrc() async {
    final r = await FilePicker.platform.pickFiles(type: FileType.any);
    final p = r?.files.single.path;
    if (p == null) return;
    String text;
    try {
      text = await File(p).readAsString();
    } catch (_) {
      text = latin1.decode(await File(p).readAsBytes());
    }
    _js('LeylyNative.onLrc(${jsonEncode(text)})');
  }

  @override
  void dispose() {
    _timer?.cancel();
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop) return;
          final r = await _c.runJavaScriptReturningResult('window.LeylyNative.onBack()');
          if (r.toString() != 'true') SystemNavigator.pop();
        },
        child: Scaffold(
          backgroundColor: const Color(0xFF0C0A14),
          body: SafeArea(child: WebViewWidget(controller: _c)),
        ),
      );
}
