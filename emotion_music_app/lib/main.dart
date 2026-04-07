import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart'
    show debugPrint, defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:synchronized/synchronized.dart';

/// Optional: override API hostname, e.g.
/// `flutter run --dart-define=API_HOST=192.168.1.5`
const String _kApiHostDefine = String.fromEnvironment('API_HOST');

const String kApiPort = '8765';

List<CameraDescription> cameras = [];

String resolveServerHost() {
  if (_kApiHostDefine.isNotEmpty) return _kApiHostDefine;
  if (kIsWeb) {
    final h = Uri.base.host.toLowerCase();
    final local = h == 'localhost' || h == '127.0.0.1' || h.isEmpty;
    if (local) return '127.0.0.1';
    return Uri.base.host;
  }
  if (defaultTargetPlatform == TargetPlatform.android) {
    return '10.0.2.2';
  }
  return '172.27.158.190';
}

void showErrorDialog(BuildContext context, String message) {
  showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('連線問題'),
      content: SingleChildScrollView(child: SelectableText(message)),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('確定'),
        ),
      ],
    ),
  );
}

double? _coerceDouble(dynamic value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value);
  return null;
}

/// Infers valence/arousal (0–1) from free-text mood; used to strengthen recommendations if the backend ignores text.
/// When [matched] is true, the client merges with higher weight into /recommend and may skip backend lists that clearly conflict with the text.
({double valence, double arousal, bool matched}) inferMoodFromUserText(
  String raw,
) {
  if (raw.trim().isEmpty) {
    return (valence: 0.5, arousal: 0.5, matched: false);
  }
  final lower = raw.toLowerCase();

  final vals = <double>[];
  final aros = <double>[];
  void add(double v, double a) {
    vals.add(v.clamp(0.0, 1.0));
    aros.add(a.clamp(0.0, 1.0));
  }

  bool zh(String s) => raw.contains(s);

  // Negative / low valence first so "unhappy" is not misread as happy
  if (lower.contains('unhappy') ||
      lower.contains('not happy') ||
      lower.contains('miserable')) {
    add(0.12, 0.45);
  }
  if (zh('難過') ||
      zh('傷心') ||
      zh('沮喪') ||
      lower.contains('sad') ||
      lower.contains('depressed') ||
      lower.contains('gloomy') ||
      lower.contains('blue')) {
    add(0.15, 0.38);
  }
  if (zh('害怕') ||
      zh('焦慮') ||
      zh('緊張') ||
      lower.contains('fear') ||
      lower.contains('scared') ||
      lower.contains('afraid') ||
      lower.contains('anxious')) {
    add(0.22, 0.78);
  }
  if (zh('生氣') ||
      zh('憤怒') ||
      lower.contains('angry') ||
      lower.contains('mad') ||
      lower.contains('furious')) {
    add(0.18, 0.88);
  }

  // Positive
  if (lower.contains('happy') ||
      lower.contains('joy') ||
      lower.contains('cheerful') ||
      lower.contains('glad') ||
      lower.contains('delighted')) {
    add(0.9, 0.52);
  }
  if (zh('開心') ||
      zh('高興') ||
      zh('快樂') ||
      zh('愉快') ||
      zh('喜悅')) {
    add(0.9, 0.5);
  }
  if (lower.contains('excited') ||
      lower.contains('thrilled') ||
      zh('興奮')) {
    add(0.78, 0.88);
  }
  if (lower.contains('love') ||
      lower.contains('lovely') ||
      zh('喜歡') ||
      zh('戀愛')) {
    add(0.85, 0.48);
  }

  // Calm
  if (lower.contains('calm') ||
      lower.contains('relaxed') ||
      lower.contains('peaceful') ||
      zh('平靜') ||
      zh('放鬆')) {
    add(0.55, 0.22);
  }

  if (vals.isEmpty) {
    return (valence: 0.5, arousal: 0.5, matched: false);
  }

  final mv =
      vals.reduce((x, y) => x + y) / vals.length;
  final ma =
      aros.reduce((x, y) => x + y) / aros.length;
  return (valence: mv, arousal: ma, matched: true);
}

/// Merges backend V/A with text-inferred values (higher weight when text matches keywords)
({double valence, double arousal}) mergeValenceArousalWithMoodText({
  required double apiValence,
  required double apiArousal,
  required String moodText,
}) {
  final m = inferMoodFromUserText(moodText);
  if (!m.matched) {
    return (valence: apiValence, arousal: apiArousal);
  }
  const wText = 0.72;
  const wApi = 0.28;
  return (
    valence: (wText * m.valence + wApi * apiValence).clamp(0.0, 1.0),
    arousal: (wText * m.arousal + wApi * apiArousal).clamp(0.0, 1.0),
  );
}

/// Preview/stream URL fields on a recommendation item (first non-empty wins)
String? songAudioUrlRaw(Map<dynamic, dynamic> song) {
  for (final key in [
    'preview_url',
    'audio_url',
    'stream_url',
    'mp3_url',
    'url',
  ]) {
    final s = song[key]?.toString().trim();
    if (s != null && s.isNotEmpty) return s;
  }
  return null;
}

/// Resolves a relative path (e.g. `/static/x.mp3`) to an absolute URL on the API host
Uri? resolveSongPlaybackUri(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri != null &&
      uri.hasScheme &&
      (uri.scheme == 'http' || uri.scheme == 'https')) {
    return uri;
  }
  final host = resolveServerHost();
  final path = trimmed.startsWith('/') ? trimmed : '/$trimmed';
  return Uri.parse('http://$host:$kApiPort$path');
}

String _formatDurationMmSs(Duration d) {
  if (d.inMilliseconds < 0) return '0:00';
  final totalSec = d.inSeconds;
  final m = totalSec ~/ 60;
  final s = totalSec % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}

/// Converts the recommendations list to a list of maps for the playback queue
List<Map<dynamic, dynamic>> queueMapsFromRecommendations(List<dynamic> raw) {
  final out = <Map<dynamic, dynamic>>[];
  for (final e in raw) {
    if (e is Map) out.add(e);
  }
  return out;
}

typedef PlayFromRecommendationsCallback = Future<void> Function(
  Map<dynamic, dynamic> song, {
  required List<Map<dynamic, dynamic>> queue,
  required int queueIndex,
});

/// Bottom preview bar: seek, pause/resume, previous/next track, close
class _StreamingMiniPlayer extends StatelessWidget {
  const _StreamingMiniPlayer({
    required this.player,
    required this.song,
    required this.onDismiss,
    this.onSkipPrevious,
    this.onSkipNext,
  });

  final AudioPlayer player;
  final Map<dynamic, dynamic> song;
  final VoidCallback onDismiss;
  final VoidCallback? onSkipPrevious;
  final VoidCallback? onSkipNext;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = song['title']?.toString() ?? '';
    final artist = song['artist']?.toString() ?? '';
    final cover = song['cover_url']?.toString() ?? '';

    return Material(
      elevation: 6,
      color: theme.colorScheme.surfaceContainerHighest,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          StreamBuilder<Duration>(
            stream: player.positionStream,
            builder: (context, _) {
              final pos = player.position;
              final dur = player.duration ?? Duration.zero;
              final maxMs = dur.inMilliseconds;
              final posMs = pos.inMilliseconds.clamp(0, maxMs > 0 ? maxMs : 0);

              return Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
                child: Row(
                  children: [
                    SizedBox(
                      width: 40,
                      child: Text(
                        _formatDurationMmSs(pos),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    Expanded(
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 3,
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 6,
                          ),
                          overlayShape: const RoundSliderOverlayShape(
                            overlayRadius: 14,
                          ),
                        ),
                        child: Slider(
                          value: maxMs > 0 ? posMs.toDouble() : 0,
                          max: maxMs > 0 ? maxMs.toDouble() : 1,
                          onChanged: maxMs > 0
                              ? (v) {
                                  player.seek(
                                    Duration(milliseconds: v.round()),
                                  );
                                }
                              : null,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 40,
                      child: Text(
                        maxMs > 0 ? _formatDurationMmSs(dur) : '--:--',
                        textAlign: TextAlign.end,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 4, 6),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.network(
                    cover,
                    width: 48,
                    height: 48,
                    fit: BoxFit.cover,
                    errorBuilder: (context, error, stackTrace) => Container(
                      width: 48,
                      height: 48,
                      color: theme.colorScheme.surfaceContainerHigh,
                      child: Icon(
                        Icons.music_note,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title.isEmpty ? '試聽中' : title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (onSkipPrevious != null)
                  IconButton(
                    tooltip: '上一首',
                    icon: const Icon(Icons.skip_previous),
                    iconSize: 32,
                    onPressed: onSkipPrevious,
                  ),
                StreamBuilder<PlayerState>(
                  stream: player.playerStateStream,
                  builder: (context, snap) {
                    final state = snap.data?.processingState;
                    final buffering = state == ProcessingState.loading ||
                        state == ProcessingState.buffering;
                    if (buffering) {
                      return const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      );
                    }
                    return StreamBuilder<bool>(
                      stream: player.playingStream,
                      builder: (context, playingSnap) {
                        final playing = playingSnap.data ?? false;
                        return IconButton(
                          tooltip: playing ? '暫停' : '播放',
                          icon: Icon(
                            playing
                                ? Icons.pause_circle_filled
                                : Icons.play_circle_filled,
                            size: 44,
                          ),
                          color: theme.colorScheme.primary,
                          onPressed: () {
                            if (playing) {
                              player.pause();
                            } else {
                              player.play();
                            }
                          },
                        );
                      },
                    );
                  },
                ),
                if (onSkipNext != null)
                  IconButton(
                    tooltip: '下一首',
                    icon: const Icon(Icons.skip_next),
                    iconSize: 32,
                    onPressed: onSkipNext,
                  ),
                IconButton(
                  tooltip: '關閉試聽列',
                  icon: const Icon(Icons.close),
                  onPressed: onDismiss,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Single recommendation card (same layout as the mood-slider tab)
Widget buildSongRecommendationCard(
  BuildContext context,
  Map<dynamic, dynamic> song,
  List<dynamic> recommendationList,
  int indexInList,
  PlayFromRecommendationsCallback onPlaySong,
) {
  final audioRaw = songAudioUrlRaw(song);
  final canPlay = audioRaw != null;

  return Card(
    elevation: 4,
    margin: const EdgeInsets.only(bottom: 12),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    child: ListTile(
      contentPadding: const EdgeInsets.all(8),
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(8.0),
        child: Image.network(
          song['cover_url']?.toString() ?? '',
          width: 60,
          height: 60,
          fit: BoxFit.cover,
          errorBuilder: (context, error, stackTrace) => Container(
            width: 60,
            height: 60,
            color: Colors.grey,
            child: const Icon(Icons.music_note, color: Colors.white),
          ),
        ),
      ),
      title: Text(
        song['title']?.toString() ?? '',
        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
      ),
      subtitle: Text(
        '${song['artist']}\n和你情緒的距離: ${song['distance']}'
        '${canPlay ? '' : '\n（無試聽網址：請後端提供 preview_url 或 audio_url）'}',
      ),
      trailing: IconButton(
        tooltip: canPlay ? '播放' : '無試聽連結',
        icon: Icon(
          Icons.play_circle_fill,
          size: 36,
          color: canPlay ? Colors.deepPurpleAccent : Colors.grey,
        ),
        onPressed: canPlay
            ? () => onPlaySong(
                  song,
                  queue: queueMapsFromRecommendations(recommendationList),
                  queueIndex: indexInList,
                )
            : () {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      '此曲沒有試聽網址。請在 recommendations 內加入 preview_url 或 audio_url（可為完整 http(s) 或相對於 API 的路徑）。',
                    ),
                  ),
                );
              },
      ),
    ),
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Do not call availableCameras() here: on web it triggers getUserMedia/permissions; open camera via "Use camera" instead
  runApp(const EmotionMusicApp());
}

class EmotionMusicApp extends StatelessWidget {
  const EmotionMusicApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TripleWood Emotion Music',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.deepPurple,
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const AppShell(),
    );
  }
}

class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int _index = 0;
  late final AudioPlayer _previewPlayer;
  StreamSubscription<PlayerState>? _playerStateSub;

  /// Currently previewing track (shown on the bottom bar)
  Map<dynamic, dynamic>? _nowPlayingSong;

  /// Playback queue (order from last "play from list"; wraps)
  List<Map<dynamic, dynamic>> _playQueue = [];
  int _queueIndex = 0;
  bool _autoAdvanceInFlight = false;
  final Lock _audioTrackLock = Lock();

  /// just_audio emits [ProcessingState.completed] on stop/track change; if that runs while [_audioTrackLock] is held,
  /// awaiting the same lock inside [_onTrackPlaybackCompleted] deadlocks and breaks previous/next.
  bool _suppressTrackCompleted = false;

  @override
  void initState() {
    super.initState();
    _previewPlayer = AudioPlayer();
    _playerStateSub = _previewPlayer.playerStateStream.listen((state) {
      if (!mounted) return;
      if (state.processingState == ProcessingState.completed) {
        if (_suppressTrackCompleted) return;
        unawaited(_onTrackPlaybackCompleted());
      }
    });
  }

  @override
  void dispose() {
    _playerStateSub?.cancel();
    _previewPlayer.dispose();
    super.dispose();
  }

  /// Walks forward (wrapping) from [afterIndex] and returns the first index with a preview URL
  int? _firstPlayableForwardAfter(int afterIndex) {
    final n = _playQueue.length;
    if (n == 0) return null;
    for (var s = 1; s <= n; s++) {
      final i = (afterIndex + s) % n;
      if (songAudioUrlRaw(_playQueue[i]) != null) return i;
    }
    return null;
  }

  /// Walks backward (wrapping) from [beforeIndex] and returns the first index with a preview URL
  int? _firstPlayableBackwardBefore(int beforeIndex) {
    final n = _playQueue.length;
    if (n == 0) return null;
    for (var s = 1; s <= n; s++) {
      final i = ((beforeIndex - s) % n + n) % n;
      if (songAudioUrlRaw(_playQueue[i]) != null) return i;
    }
    return null;
  }

  Future<void> _loadAndPlayQueueIndex(int index) {
    return _audioTrackLock.synchronized(() async {
      _suppressTrackCompleted = true;
      try {
        if (_playQueue.isEmpty) return;
        final safe = index.clamp(0, _playQueue.length - 1);
        final song = _playQueue[safe];
        final raw = songAudioUrlRaw(song);
        if (raw == null) return;
        final uri = resolveSongPlaybackUri(raw);
        if (uri == null) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('無法解析試聽網址')),
          );
          return;
        }
        try {
          // Always stop before switching; on some platforms after completed or repeated setAudioSource
          // the old audio keeps playing while only the UI updates.
          try {
            await _previewPlayer.stop();
          } catch (_) {}
          await _previewPlayer.setAudioSource(AudioSource.uri(uri));
          if (!mounted) return;
          setState(() {
            _queueIndex = safe;
            _nowPlayingSong = song;
          });
          await _previewPlayer.play();
        } catch (e) {
          if (!mounted) return;
          debugPrint('play error: $e');
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                '無法播放（請確認網址有效、HTTPS／CORS）：$e',
              ),
            ),
          );
        }
      } finally {
        _suppressTrackCompleted = false;
      }
    });
  }

  Future<void> _playFromRecommendations(
    Map<dynamic, dynamic> song, {
    required List<Map<dynamic, dynamic>> queue,
    required int queueIndex,
  }) async {
    if (queue.isEmpty) return;
    final idx = queueIndex.clamp(0, queue.length - 1);
    setState(() {
      _playQueue = List<Map<dynamic, dynamic>>.from(queue);
      _queueIndex = idx;
    });
    await _loadAndPlayQueueIndex(_queueIndex);
  }

  Future<void> _miniPlayerSkipNext() async {
    if (_playQueue.isEmpty) return;
    final next = _firstPlayableForwardAfter(_queueIndex);
    if (next == null) return;
    await _loadAndPlayQueueIndex(next);
  }

  Future<void> _miniPlayerSkipPrevious() async {
    if (_playQueue.isEmpty) return;
    final prev = _firstPlayableBackwardBefore(_queueIndex);
    if (prev == null) return;
    await _loadAndPlayQueueIndex(prev);
  }

  Future<void> _onTrackPlaybackCompleted() async {
    if (!mounted || _autoAdvanceInFlight) return;
    if (_playQueue.isEmpty || _nowPlayingSong == null) return;
    final nextIdx = _firstPlayableForwardAfter(_queueIndex);
    if (nextIdx == null) return;
    _autoAdvanceInFlight = true;
    try {
      await _loadAndPlayQueueIndex(nextIdx);
    } finally {
      _autoAdvanceInFlight = false;
    }
  }

  Future<void> _dismissMiniPlayer() async {
    await _audioTrackLock.synchronized(() async {
      if (!mounted) return;
      // Clear queue and UI first; otherwise completed from stop() makes [_onTrackPlaybackCompleted]
      // think auto-advance is still needed, conflicting with dismiss and blocking later playback.
      setState(() {
        _nowPlayingSong = null;
        _playQueue = [];
        _queueIndex = 0;
      });
      _suppressTrackCompleted = true;
      try {
        try {
          await _previewPlayer.stop();
        } catch (_) {}
      } finally {
        _suppressTrackCompleted = false;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final hasQueue = _playQueue.isNotEmpty;
    return Scaffold(
      body: IndexedStack(
        index: _index,
        children: [
          MusicRecommenderScreen(onPlaySong: _playFromRecommendations),
          FaceCameraScreen(onPlaySong: _playFromRecommendations),
        ],
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_nowPlayingSong != null)
              _StreamingMiniPlayer(
                player: _previewPlayer,
                song: _nowPlayingSong!,
                onDismiss: () {
                  _dismissMiniPlayer();
                },
                onSkipPrevious:
                    hasQueue ? () => unawaited(_miniPlayerSkipPrevious()) : null,
                onSkipNext: hasQueue ? () => unawaited(_miniPlayerSkipNext()) : null,
              ),
            NavigationBar(
              selectedIndex: _index,
              onDestinationSelected: (i) => setState(() => _index = i),
              destinations: const [
                NavigationDestination(
                  icon: Icon(Icons.tune),
                  label: '情緒指數',
                ),
                NavigationDestination(
                  icon: Icon(Icons.camera_alt),
                  label: '臉部偵測',
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class MusicRecommenderScreen extends StatefulWidget {
  const MusicRecommenderScreen({
    super.key,
    required this.onPlaySong,
  });

  final PlayFromRecommendationsCallback onPlaySong;

  @override
  State<MusicRecommenderScreen> createState() => _MusicRecommenderScreenState();
}

class _MusicRecommenderScreenState extends State<MusicRecommenderScreen> {
  double _valence = 0.5;
  double _arousal = 0.5;

  List<dynamic> _recommendations = [];
  bool _isLoading = false;

  String get _serverHost => resolveServerHost();

  Future<void> fetchRecommendations() async {
    setState(() {
      _isLoading = true;
    });

    try {
      final url = Uri.parse(
        'http://$_serverHost:$kApiPort/recommend?valence=$_valence&arousal=$_arousal',
      );

      final response = await http.get(url);

      if (response.statusCode == 200) {
        final data = json.decode(response.body) as Map<String, dynamic>;
        if (!mounted) return;
        setState(() {
          _recommendations = data['recommendations'] as List<dynamic>? ?? [];
        });
        if (mounted && _recommendations.isNotEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('已取得 ${_recommendations.length} 首推薦'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      } else {
        if (!mounted) return;
        showErrorDialog(context, '伺服器錯誤: ${response.statusCode}');
      }
    } catch (e) {
      if (!mounted) return;
      showErrorDialog(
        context,
        '無法連到 http://$_serverHost:$kApiPort\n'
        '1) 同一瀏覽器開啟（應看到 JSON）：\n'
        '   http://127.0.0.1:$kApiPort/recommend?valence=0.5&arousal=0.5\n'
        '2) Flask：app.run(host="0.0.0.0", port=$kApiPort)；並 CORS 允許來源（見 api/cors_snippet.py）。\n'
        '3) 遠端 API：flutter run -d chrome --dart-define=API_HOST=你的主機名或IP\n'
        '詳情: $e',
      );
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('TripleWood 情緒點歌系統'),
        centerTitle: true,
        elevation: 0,
      ),
      body: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '調整當下情緒：',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('負向情緒', style: TextStyle(color: Colors.grey)),
                Text(
                  '正向值 (Valence): ${_valence.toStringAsFixed(2)}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const Text('正向情緒', style: TextStyle(color: Colors.grey)),
              ],
            ),
            Slider(
              value: _valence,
              min: 0.0,
              max: 1.0,
              activeColor: Colors.orangeAccent,
              onChanged: (value) => setState(() => _valence = value),
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('平靜', style: TextStyle(color: Colors.grey)),
                Text(
                  '激動值 (Arousal): ${_arousal.toStringAsFixed(2)}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const Text('激動', style: TextStyle(color: Colors.grey)),
              ],
            ),
            Slider(
              value: _arousal,
              min: 0.0,
              max: 1.0,
              activeColor: Colors.redAccent,
              onChanged: (value) => setState(() => _arousal = value),
            ),
            const SizedBox(height: 20),
            Center(
              child: FilledButton.icon(
                onPressed: _isLoading ? null : fetchRecommendations,
                icon: const Icon(Icons.music_note),
                label: const Text('獲取推薦歌曲', style: TextStyle(fontSize: 16)),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
                ),
              ),
            ),
            const SizedBox(height: 24),
            const Text(
              '為您推薦：',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : _recommendations.isEmpty
                      ? const Center(
                          child: Text(
                            '請調整上方拉桿並按下按鈕',
                            style: TextStyle(color: Colors.grey),
                          ),
                        )
                      : ListView.builder(
                          itemCount: _recommendations.length,
                          itemBuilder: (context, index) {
                            final song = _recommendations[index] as Map;
                            return buildSongRecommendationCard(
                              context,
                              song,
                              _recommendations,
                              index,
                              widget.onPlaySong,
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }
}

class FaceCameraScreen extends StatefulWidget {
  const FaceCameraScreen({
    super.key,
    required this.onPlaySong,
  });

  final PlayFromRecommendationsCallback onPlaySong;

  @override
  State<FaceCameraScreen> createState() => _FaceCameraScreenState();
}

class _FaceCameraScreenState extends State<FaceCameraScreen> {
  CameraController? _controller;
  final TextEditingController _moodController = TextEditingController();

  bool _isCameraInitialized = false;
  bool _cameraInitFailed = false;
  bool _openingCamera = false;
  bool _isCapturing = false;
  bool _isLoading = false;

  /// Recommendations in the same shape as the slider tab (from predict_face or follow-up GET /recommend)
  List<dynamic> _faceRecommendations = [];
  bool _faceAnalysisAttempted = false;

  /// Still frame after capture (can retake before calling predict_face)
  Uint8List? _capturedImageBytes;

  String get _predictUrl =>
      'http://${resolveServerHost()}:$kApiPort/predict_face';

  Future<void> _initCamera() async {
    await _controller?.dispose();
    _controller = null;
    if (mounted) {
      setState(() {
        _isCameraInitialized = false;
        _cameraInitFailed = false;
      });
    }

    if (cameras.isEmpty) return;

    final CameraDescription camera = cameras.firstWhere(
      (c) => c.lensDirection == CameraLensDirection.front,
      orElse: () => cameras.length > 1 ? cameras[1] : cameras.first,
    );

    _controller = CameraController(
      camera,
      ResolutionPreset.medium,
      enableAudio: false,
    );
    try {
      await _controller!.initialize();
      if (mounted) {
        setState(() {
          _isCameraInitialized = true;
          _cameraInitFailed = false;
        });
      }
    } catch (e) {
      debugPrint('Camera initialization error: $e');
      if (mounted) {
        setState(() => _cameraInitFailed = true);
      }
    }
  }

  /// Enumerate cameras and init preview only after the user taps "Use camera" (avoids opening camera on entry)
  Future<void> _reloadCamerasAndInit() async {
    if (_isLoading || _openingCamera) return;
    if (!mounted) return;
    setState(() {
      _openingCamera = true;
      _cameraInitFailed = false;
      _capturedImageBytes = null;
    });
    try {
      try {
        cameras = await availableCameras();
      } catch (e, st) {
        debugPrint('availableCameras: $e\n$st');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('無法取得相機清單: $e')),
          );
        }
        return;
      }
      if (!mounted) return;
      await _initCamera();
      if (mounted && !_isCameraInitialized && !_cameraInitFailed) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('仍無法開啟相機，請允許相機權限後再按「使用鏡頭」'),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _openingCamera = false);
      }
    }
  }

  /// Releases the camera and returns to the "camera not started" state
  Future<void> _closeCamera() async {
    if (_openingCamera || _isCapturing) return;
    final c = _controller;
    final hadCapture = _capturedImageBytes != null;
    if (c == null && !hadCapture) return;
    await c?.dispose();
    _controller = null;
    if (!mounted) return;
    setState(() {
      _isCameraInitialized = false;
      _cameraInitFailed = false;
      _capturedImageBytes = null;
    });
  }

  @override
  void dispose() {
    _controller?.dispose();
    _moodController.dispose();
    super.dispose();
  }

  Future<void> _hydrateRecommendationsFromFaceResponse(
    Map<String, dynamic> data,
    String moodText,
  ) async {
    final mood = inferMoodFromUserText(moodText);
    final raw = data['recommendations'];
    // When the user text matches mood keywords, call /recommend with merged V/A so a backend that ignores text does not always return sad tracks
    if (raw is List && raw.isNotEmpty && !mood.matched) {
      if (!mounted) return;
      setState(() => _faceRecommendations = List<dynamic>.from(raw));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已取得 ${_faceRecommendations.length} 首推薦'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }

    final apiV = _coerceDouble(data['valence']) ?? 0.5;
    final apiA = _coerceDouble(data['arousal']) ?? 0.5;
    final merged = mergeValenceArousalWithMoodText(
      apiValence: apiV,
      apiArousal: apiA,
      moodText: moodText,
    );
    final v = merged.valence;
    final a = merged.arousal;
    final qp = <String, String>{
      'valence': v.toStringAsFixed(4),
      'arousal': a.toStringAsFixed(4),
    };
    final trimmedMood = moodText.trim();
    if (trimmedMood.isNotEmpty) {
      qp['mood_text'] = trimmedMood;
    }
    final url = Uri.parse(
      'http://${resolveServerHost()}:$kApiPort/recommend',
    ).replace(queryParameters: qp);
    try {
      final r = await http.get(url);
      if (!mounted) return;
      if (r.statusCode == 200) {
        final body = jsonDecode(r.body) as Map<String, dynamic>;
        final list = body['recommendations'] as List<dynamic>? ?? [];
        setState(() => _faceRecommendations = List<dynamic>.from(list));
        if (mounted && _faceRecommendations.isNotEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('已取得 ${_faceRecommendations.length} 首推薦'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      } else {
        showErrorDialog(context, '取得推薦清單失敗: HTTP ${r.statusCode}');
      }
    } catch (e) {
      if (mounted) {
        showErrorDialog(context, '取得推薦清單失敗: $e');
      }
    }
  }

  Future<void> _runPredictionWithBase64(String base64Image) async {
    final moodText = _moodController.text;
    setState(() {
      _isLoading = true;
      _faceAnalysisAttempted = true;
      _faceRecommendations = [];
    });
    try {
      final response = await http.post(
        Uri.parse(_predictUrl),
        headers: const {'Content-Type': 'application/json'},
        body: jsonEncode({
          'image': base64Image,
          'text': moodText,
        }),
      );

      if (!mounted) return;

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        if (!mounted) return;
        await _hydrateRecommendationsFromFaceResponse(data, moodText);
      } else {
        showErrorDialog(context, '伺服器錯誤: ${response.statusCode}');
      }
    } catch (e) {
      if (mounted) {
        showErrorDialog(
          context,
          '連線失敗，請檢查網路、CORS 或 IP 設定\n錯誤: $e',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _capturePhoto() async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    if (_isCapturing || _isLoading) return;
    setState(() => _isCapturing = true);
    try {
      final XFile photo = await _controller!.takePicture();
      final bytes = await photo.readAsBytes();
      if (!mounted) return;
      setState(() {
        _capturedImageBytes = bytes;
        _isCapturing = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _isCapturing = false);
        showErrorDialog(context, '拍照失敗: $e');
      }
    }
  }

  /// Clears the still and re-inits the camera so live preview resumes (some platforms freeze preview after takePicture)
  Future<void> _retakePhoto() async {
    if (_isLoading || _openingCamera) return;
    if (!mounted) return;
    setState(() {
      _capturedImageBytes = null;
      _openingCamera = true;
    });
    try {
      if (cameras.isEmpty) {
        try {
          cameras = await availableCameras();
        } catch (e, st) {
          debugPrint('availableCameras (retake): $e\n$st');
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('無法重新開啟相機: $e')),
            );
          }
          return;
        }
      }
      if (!mounted) return;
      await _initCamera();
      if (mounted && !_isCameraInitialized && !_cameraInitFailed) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('仍無法開啟相機預覽，請再按「使用鏡頭」'),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _openingCamera = false);
      }
    }
  }

  Future<void> _submitRecommendationsFromCaptured() async {
    if (_isLoading || _capturedImageBytes == null) return;
    await _runPredictionWithBase64(base64Encode(_capturedImageBytes!));
  }

  bool get _canGetRecommendations =>
      !_isLoading && _capturedImageBytes != null;

  /// Primary control shows "Close camera" when preview is on or a captured frame is shown
  bool get _cameraSessionOpen =>
      (_isCameraInitialized &&
          _controller != null &&
          _controller!.value.isInitialized) ||
      _capturedImageBytes != null;

  Widget _buildPreviewArea() {
    final camReady = _isCameraInitialized &&
        _controller != null &&
        _controller!.value.isInitialized;

    if (_capturedImageBytes != null) {
      return Container(
        height: 300,
        width: double.infinity,
        decoration: BoxDecoration(
          color: Colors.black,
          borderRadius: BorderRadius.circular(12),
        ),
        clipBehavior: Clip.hardEdge,
        child: Image.memory(
          _capturedImageBytes!,
          fit: BoxFit.cover,
          width: double.infinity,
        ),
      );
    }

    if (camReady) {
      return SizedBox(
        height: 300,
        width: double.infinity,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: CameraPreview(_controller!),
        ),
      );
    }

    if (_cameraInitFailed) {
      return Container(
        height: 300,
        width: double.infinity,
        decoration: BoxDecoration(
          color: Colors.black,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              kIsWeb
                  ? '相機無法啟動，請按「使用鏡頭」重試並允許權限。\n（非 HTTPS 時，鏡頭通常僅限本機 localhost）'
                  : '相機無法啟動，請按「使用鏡頭」重試並允許權限。',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70),
            ),
          ),
        ),
      );
    }

    if (_openingCamera ||
        (cameras.isNotEmpty && !camReady && !_cameraInitFailed)) {
      return Container(
        height: 300,
        width: double.infinity,
        decoration: BoxDecoration(
          color: Colors.black,
          borderRadius: BorderRadius.circular(12),
        ),
        child: const Center(
          child: CircularProgressIndicator(color: Colors.white),
        ),
      );
    }

    return Container(
      height: 300,
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(12),
      ),
      clipBehavior: Clip.hardEdge,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            kIsWeb
                ? '相機尚未開啟。請先按下方「使用鏡頭」啟動預覽。\n'
                    '（非 HTTPS 時，鏡頭通常僅限本機 localhost）'
                : '相機尚未開啟。請先按下方「使用鏡頭」啟動預覽。',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          kIsWeb ? '情緒音樂推薦 · 臉部（網頁）' : '情緒音樂推薦 · 臉部',
        ),
      ),
      body: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildPreviewArea(),
              const SizedBox(height: 12),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: (_isLoading || _openingCamera || _isCapturing)
                        ? null
                        : (_cameraSessionOpen
                            ? _closeCamera
                            : _reloadCamerasAndInit),
                    icon: Icon(
                      _cameraSessionOpen
                          ? Icons.videocam_off_outlined
                          : Icons.videocam_outlined,
                    ),
                    label: Text(_cameraSessionOpen ? '關閉相機' : '使用鏡頭'),
                  ),
                  if (_isCameraInitialized &&
                      _controller != null &&
                      _controller!.value.isInitialized &&
                      _capturedImageBytes == null)
                    FilledButton.icon(
                      onPressed: (_isLoading || _isCapturing)
                          ? null
                          : _capturePhoto,
                      icon: _isCapturing
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.camera_alt_outlined),
                      label: Text(_isCapturing ? '拍照中…' : '拍照'),
                    ),
                  if (_capturedImageBytes != null)
                    OutlinedButton.icon(
                      onPressed: _isLoading ? null : _retakePhoto,
                      icon: const Icon(Icons.refresh),
                      label: const Text('重新拍攝'),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _moodController,
                decoration: const InputDecoration(
                  labelText: '輸入現在的心情...',
                  hintText: '例：happy、relaxed（會加強影響推薦曲風）',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.mood),
                ),
              ),
              const SizedBox(height: 20),
              SizedBox(
                height: 50,
                child: FilledButton.icon(
                  onPressed: _canGetRecommendations
                      ? _submitRecommendationsFromCaptured
                      : null,
                  icon: const Icon(Icons.music_note),
                  label: const Text('獲取推薦歌曲', style: TextStyle(fontSize: 18)),
                ),
              ),
              const SizedBox(height: 24),
              const Text(
                '為您推薦：',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              if (_isLoading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Column(
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(height: 10),
                      Text('AI 正在分析您的臉部特徵與文字...'),
                    ],
                  ),
                )
              else if (_faceRecommendations.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Center(
                    child: Text(
                      _faceAnalysisAttempted
                          ? '未取得推薦歌曲。請確認後端在 predict_face 回傳 recommendations，\n或回傳 valence／arousal 以便呼叫 /recommend。'
                          : '請先「拍照」，滿意後再按「獲取推薦歌曲」以獲取推薦歌曲清單。',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.grey),
                    ),
                  ),
                )
              else
                ListView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: _faceRecommendations.length,
                  itemBuilder: (context, index) {
                    final song = _faceRecommendations[index] as Map;
                    return buildSongRecommendationCard(
                      context,
                      song,
                      _faceRecommendations,
                      index,
                      widget.onPlaySong,
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}
