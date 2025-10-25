import 'dart:async';
import 'dart:convert';
// import 'dart:io'; // No longer needed for file I/O
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_sound/flutter_sound.dart';
import 'package:just_audio/just_audio.dart';
import 'package:permission_handler/permission_handler.dart';
// import 'package:path_provider/path_provider.dart'; // No longer needed for file paths
import 'package:http/http.dart' as http;


// --- CONFIGURATION ---
const String BACKEND_REST_URL = "http://192.168.1.7:8080/api/teach";

// --- END CONFIGURATION ---


void main() {
  runApp(const AiTeacherApp());
}


class AiTeacherApp extends StatelessWidget {
  const AiTeacherApp({super.key});


  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AI Teacher',
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.blue,
          brightness: Brightness.dark,
        ),
      ),
      home: const HomePage(),
    );
  }
}


class HomePage extends StatefulWidget {
  const HomePage({super.key});


  @override
  State<HomePage> createState() => _HomePageState();
}


// Custom AudioSource for playing from memory bytes
class ByteAudioSource extends StreamAudioSource {
  final List<int> bytes;
  ByteAudioSource(this.bytes);


  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    final sublist = bytes.sublist(start ?? 0, end ?? bytes.length);
    return StreamAudioResponse(
      sourceLength: bytes.length,
      contentLength: sublist.length,
      offset: start ?? 0,
      stream: Stream.value(sublist),
      contentType: 'audio/mpeg', // We get MP3 from the backend
    );
  }
}


class _HomePageState extends State<HomePage> {
  // State variables
  String _statusText = "Press and hold the button to speak";
  bool _isRecording = false;
  bool _isPlaying = false;
  bool _isProcessing = false;


  // App Clients
  final FlutterSoundRecorder _recorder = FlutterSoundRecorder();
  final AudioPlayer _player = AudioPlayer();


  // --- FIX: Change StreamController type from <Food> to <Uint8List> ---
  StreamController<Uint8List>? _recordingDataController;
  StreamSubscription<Uint8List>? _recordingDataSubscription;
  List<Uint8List> _audioChunks = []; // Store audio chunks in memory
  // --- END FIX ---


  @override
  void initState() {
    super.initState();
    _init();
  }


  Future<void> _init() async {
    final status = await Permission.microphone.request();
    if (status != PermissionStatus.granted) {
      setState(() => _statusText = "Microphone permission is required.");
      return;
    }
    await _recorder.openRecorder();


    _player.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed) {
        setState(() {
          _isPlaying = false;
          _statusText = "Press and hold the button to speak";
        });
      }
    });
  }


  @override
  void dispose() {
    _recorder.closeRecorder();
    _player.dispose();
    _recordingDataSubscription?.cancel(); // Cancel subscription
    _recordingDataController?.close(); // Close controller
    super.dispose();
  }


  /// Called when the user presses the button
  Future<void> _startRecording() async {
    if (_isProcessing) return;


    if (_isPlaying) {
      await _player.stop();
      setState(() {
        _isPlaying = false;
      });
    }


    try {
      // --- FIX: Reset stream and start recording to stream ---
      _audioChunks = []; // Clear previous chunks
      _recordingDataController = StreamController<Uint8List>(); // Correct type
      _recordingDataSubscription?.cancel(); // Cancel previous subscription if any

      // --- FIX: Simplify listener to directly accept Uint8List ---
      _recordingDataSubscription = _recordingDataController!.stream.listen((Uint8List data) {
        _audioChunks.add(data);
      });
      // --- END FIX ---


      if (!_recorder.isStopped) {
        await _recorder.stopRecorder();
      }
      await _recorder.closeRecorder(); // Ensure clean state
      await _recorder.openRecorder(); // Re-open


      setState(() {
        _isRecording = true;
        _statusText = "Listening...";
      });


      await _recorder.startRecorder(
        // toFile: null, // Don't record to file
        toStream: _recordingDataController!.sink, // Record to our stream controller (types now match)
        codec: Codec.pcm16, // MUST match backend expectation
        sampleRate: 16000,
        numChannels: 1,
      );
      debugPrint("Started recording to stream...");


    } catch (e) {
      debugPrint("Failed to start recorder: $e");
      setState(() => _statusText = "Failed to start recorder: $e");
    }
  }


  /// Called when the user releases the button
  Future<void> _stopRecordingAndSend() async {
    if (!_isRecording) return;


    try {
      await _recorder.stopRecorder();
      debugPrint("Recorder stopped.");


      setState(() {
        _isRecording = false;
        _isProcessing = true;
        _statusText = "Thinking...";
      });


      // --- FIX: Close stream and combine chunks from memory ---
      await _recordingDataSubscription?.cancel();
      await _recordingDataController?.close();


      if (_audioChunks.isEmpty) {
        debugPrint("No audio chunks recorded.");
        throw Exception("No audio was recorded.");
      }


      // Combine all chunks into a single byte list
      final bytesBuilder = BytesBuilder();
      for (var chunk in _audioChunks) {
        bytesBuilder.add(chunk);
      }
      final Uint8List audioBytes = bytesBuilder.toBytes();
      _audioChunks = []; // Clear chunks for next recording

      debugPrint("Combined audio data length: ${audioBytes.length}");
      if(audioBytes.isEmpty) {
        throw Exception("Recorded audio is empty.");
      }
      // --- END FIX ---




      // 2. Base64 encode
      final String audioBase64 = base64Encode(audioBytes);


      // 3. Send to backend
      debugPrint("Sending ${audioBytes.length} bytes to backend...");
      final response = await http.post(
        Uri.parse(BACKEND_REST_URL),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'audioBase64': audioBase64}),
      ).timeout(const Duration(seconds: 45));
      debugPrint("Received response from backend: ${response.statusCode}");




      setState(() {
        _isProcessing = false;
      });


      // 4. Handle response
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data['audioBase64'] != null) {
          _playAudio(data['audioBase64']);
        } else {
          throw Exception("No audio content in response.");
        }
      } else {
        debugPrint("Server Error Body: ${response.body}");
        throw Exception("Server Error: ${response.statusCode}");
      }
    } catch (e) {
      debugPrint("Error in stopRecordingAndSend: ${e.toString()}");
      setState(() {
        _isProcessing = false;
        _statusText = "Error: ${e.toString()}";
      });
    } finally {
      // No file cleanup needed anymore
      _recordingDataSubscription?.cancel();
      _recordingDataController?.close();
    }
  }


  /// Plays the Base64 audio from the server
  Future<void> _playAudio(String base64Audio) async {
    try {
      setState(() {
        _isPlaying = true;
        _statusText = "Teacher is speaking...";
      });


      final bytes = base64Decode(base64Audio);
      await _player.setAudioSource(ByteAudioSource(bytes));
      _player.play();
    } catch (e) {
      setState(() {
        _statusText = "Error playing audio: $e";
        _isPlaying = false;
      });
    }
  }


  // Helper to get button color
  Color _getButtonColor() {
    if(_isRecording) return Colors.red[600]!;
    if(_isProcessing) return Colors.grey[700]!;
    if(_isPlaying) return Colors.blue[800]!;
    return Colors.blue[600]!;
  }


  // Helper to get button icon
  IconData _getButtonIcon() {
    if(_isRecording) return Icons.stop;
    if(_isProcessing) return Icons.hourglass_empty;
    return Icons.mic;
  }


  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF1F2937),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              const Text(
                'Interactive AI Teacher',
                style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              Text(
                'Press and hold to speak.',
                style: TextStyle(fontSize: 18, color: Colors.grey[400]),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 48),


              // This is the press-and-hold button
              GestureDetector(
                onLongPressStart: (_) => _startRecording(),
                onLongPressEnd: (_) => _stopRecordingAndSend(),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  width: 140,
                  height: 140,
                  decoration: BoxDecoration(
                    color: _getButtonColor(),
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: _getButtonColor().withOpacity(0.5),
                        blurRadius: 20,
                        spreadRadius: 5,
                      ),
                    ],
                  ),
                  child: Icon(
                    _getButtonIcon(),
                    color: Colors.white,
                    size: 70,
                  ),
                ),
              ),
              const SizedBox(height: 48),
              Text(
                _statusText,
                style: TextStyle(fontSize: 18, color: Colors.grey[300]),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}




