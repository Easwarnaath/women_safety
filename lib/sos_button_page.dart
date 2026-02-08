import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:geolocator/geolocator.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:camera/camera.dart';
import 'package:path_provider/path_provider.dart';
import 'package:another_telephony/telephony.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:video_player/video_player.dart'; // Import the video_player package
import 'login_page.dart'; // optional fallback

/// 🔔 Handle background messages
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp();
  print("📩 Background message: ${message.notification?.title}");
}

class SosButtonPage extends StatefulWidget {
  const SosButtonPage({super.key});

  @override
  State<SosButtonPage> createState() => _SosButtonPageState();
}

class _SosButtonPageState extends State<SosButtonPage> {
  Timer? _timer;
  bool _isSosPressed = false;
  bool _sosActive = false;
  final Telephony telephony = Telephony.instance;
  AudioPlayer _audioPlayer = AudioPlayer();
  CameraController? _cameraController;
  StreamSubscription<Position>? _positionStreamSubscription;
  DatabaseReference? _locationRef;
  List<CameraDescription> cameras = [];
  String? _videoFilePath;

  // Controllers for video playback
  VideoPlayerController? _videoPlayerController;
  bool _isVideoPlayerInitialized = false;

  @override
  void initState() {
    super.initState();
    _initializeCamera();
    _initFirebaseAndUser();
    _initFCM();
  }

  Future<void> _initFirebaseAndUser() async {
    try {
      await Firebase.initializeApp();
      User? currentUser = FirebaseAuth.instance.currentUser;

      if (currentUser != null) {
        _locationRef = FirebaseDatabase.instanceFor(
          app: Firebase.app(),
          databaseURL: 'https://women-safety-7d343-default-rtdb.asia-southeast1.firebasedatabase.app',
        ).ref('users/${currentUser.uid}');
      } else {
        if (mounted) {
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(builder: (context) => LoginPage()),
          );
        }
      }
    } catch (e) {
      print("Firebase initialization error: $e");
    }
  }

  /// 🔔 Initialize Firebase Messaging
  Future<void> _initFCM() async {
    FirebaseMessaging messaging = FirebaseMessaging.instance;

    // Background handler
    FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);

    // Foreground message listener
    FirebaseMessaging.onMessage.listen((RemoteMessage message) {
      print("📩 Foreground message: ${message.notification?.title}");
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message.notification?.body ?? "SOS Alert!")),
        );
      }
    });

    // Subscribe to SOS topic
    await messaging.subscribeToTopic("sos_alerts");

    // Request permission (iOS)
    await messaging.requestPermission();
  }

  Future<void> _initializeCamera() async {
    try {
      cameras = await availableCameras();
      if (cameras.isNotEmpty) {
        _cameraController = CameraController(
          cameras[0],
          ResolutionPreset.medium,
          enableAudio: true,
        );
        await _cameraController?.initialize();
        if (mounted) setState(() {});
      }
    } on CameraException catch (e) {
      print('Error initializing cameras: $e');
    }
  }

  Future<void> _requestPermissions() async {
    await [
      Permission.location,
      Permission.camera,
      Permission.microphone,
      Permission.sms,
      Permission.storage,
    ].request();
  }

  /// 🚨 Send SOS: SMS + DB (Cloud Function will push FCM notification)
  Future<void> _sendSOSMessage() async {
    try {
      Position position = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
      );

      String mapsLink =
          'https://www.google.com/maps/place/${position.latitude},${position.longitude}';
      String smsMessage = '🚨 Emergency! I need help. My location: $mapsLink';

      // Send SMS
      String myNumber = '8925623940'; // Replace with your emergency number
      await telephony.sendSms(to: myNumber, message: smsMessage);

      // Push alert to Firebase
      if (_locationRef != null) {
        await _locationRef?.child('alerts').push().set({
          'lat': position.latitude,
          'long': position.longitude,
          'timestamp': ServerValue.timestamp,
          'status': 'active',
        });
      }

      print('🚨 SOS sent and logged in database.');
    } catch (e) {
      print("❌ Error sending SOS: $e");
    }
  }

  Future<void> _playAlarm() async {
    _audioPlayer.setReleaseMode(ReleaseMode.loop);
    await _audioPlayer.play(AssetSource('alarm.mp3'));
  }

  Future<void> _stopAlarm() async {
    try {
      await _audioPlayer.stop();
      await _audioPlayer.release();
      _audioPlayer = AudioPlayer(); // Re-initialize for next use
      print("🔇 Alarm stopped and released.");
    } catch (e) {
      print("❌ Error stopping alarm: $e");
    }
  }

  Future<String> _getExternalFilePath(String fileName) async {
    final Directory? extDir = await getExternalStorageDirectory();
    if (extDir == null) throw Exception("External storage not available");

    final Directory moviesDir = Directory("${extDir.path}/Movies/WomenSafety");
    if (!await moviesDir.exists()) await moviesDir.create(recursive: true);

    return "${moviesDir.path}/$fileName";
  }

  Future<void> _startVideoRecording() async {
    if (_cameraController == null || !_cameraController!.value.isInitialized) return;

    // Dispose previous player and reset state
    await _disposeVideoPlayer();
    setState(() {
      _videoFilePath = null;
      _isVideoPlayerInitialized = false;
    });

    try {
      await _cameraController!.startVideoRecording();
      print('🎥 Video recording started.');
    } on CameraException catch (e) {
      print('Error starting video recording: $e');
    }
  }

  Future<void> _stopVideoRecording() async {
    if (_cameraController == null || !_cameraController!.value.isRecordingVideo) return;

    try {
      final XFile videoFile = await _cameraController!.stopVideoRecording();
      String fileName = 'sos_${DateTime.now().millisecondsSinceEpoch}.mp4';
      final newVideoFilePath = await _getExternalFilePath(fileName);

      final File savedFile = await File(videoFile.path).copy(newVideoFilePath);
      await File(videoFile.path).delete();

      print('✅ Video saved at ${savedFile.path}');
      setState(() {
        _videoFilePath = newVideoFilePath;
      });
      // Initialize the video player with the new file
      _initializeVideoPlayer();
    } on CameraException catch (e) {
      print('Error stopping video recording: $e');
    }
  }

  // New method to initialize the video player
  Future<void> _initializeVideoPlayer() async {
    if (_videoFilePath == null) return;
    _videoPlayerController = VideoPlayerController.file(File(_videoFilePath!));
    try {
      await _videoPlayerController!.initialize();
      await _videoPlayerController!.setLooping(true); // Optional: loop video
      setState(() {
        _isVideoPlayerInitialized = true;
      });
      print("📹 Video player initialized.");
    } catch (e) {
      print("❌ Error initializing video player: $e");
    }
  }

  // New method to dispose of the video player
  Future<void> _disposeVideoPlayer() async {
    if (_videoPlayerController != null) {
      await _videoPlayerController!.dispose();
      _videoPlayerController = null;
      _isVideoPlayerInitialized = false;
      print("📹 Video player disposed.");
    }
  }

  void _shareLiveLocation() {
    _positionStreamSubscription = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
    ).listen((Position position) {
      if (_locationRef != null) {
        _locationRef?.child('location').set({
          'latitude': position.latitude,
          'longitude': position.longitude,
          'timestamp': ServerValue.timestamp,
        });
        print('Live location updated in database.');
      }
    });
  }

  void _onSosPressed() async {
    await _requestPermissions();
    setState(() => _isSosPressed = true);

    _timer = Timer(const Duration(seconds: 5), () {
      if (_isSosPressed) {
        _sendSOSMessage();
        _playAlarm();
        _startVideoRecording();
        _shareLiveLocation();

        setState(() {
          _sosActive = true;
          _isSosPressed = false;
        });
      }
    });
  }

  void _onCancel() {
    _timer?.cancel();
    setState(() => _isSosPressed = false);
  }

  void _stopSOS() async {
    try {
      _timer?.cancel();
      await _stopAlarm();

      if (_cameraController != null && _cameraController!.value.isRecordingVideo) {
        await _stopVideoRecording();
      }

      if (_positionStreamSubscription != null) {
        await _positionStreamSubscription?.cancel();
        _positionStreamSubscription = null;
        print("📍 Location stream stopped.");
      }

      setState(() => _sosActive = false);
      print("🛑 SOS stopped and resources released.");
    } catch (e) {
      print("❌ Error while stopping SOS: $e");
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _audioPlayer.dispose();
    _cameraController?.dispose();
    _positionStreamSubscription?.cancel();
    _disposeVideoPlayer(); // Clean up video player on exit
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('SOS Button')),
      // Wrapped in SingleChildScrollView to prevent overflow
      body: SingleChildScrollView(
        child: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const SizedBox(height: 30),
              ElevatedButton(
                // Disable button when SOS is active or counting down
                onPressed: _isSosPressed || _sosActive ? null : _onSosPressed,
                style: ElevatedButton.styleFrom(
                  shape: const CircleBorder(),
                  padding: const EdgeInsets.all(80),
                  backgroundColor: Colors.red,
                ),
                child: const Text('SOS', style: TextStyle(fontSize: 48, color: Colors.white)),
              ),
              if (_isSosPressed)
                Padding(
                  padding: const EdgeInsets.only(top: 20),
                  child: ElevatedButton(
                    onPressed: _onCancel,
                    style: ElevatedButton.styleFrom(backgroundColor: Colors.grey),
                    child: const Text('Cancel (5s)', style: TextStyle(color: Colors.white)),
                  ),
                ),
              if (_sosActive)
                Padding(
                  padding: const EdgeInsets.only(top: 20),
                  child: ElevatedButton(
                    onPressed: _stopSOS,
                    style: ElevatedButton.styleFrom(backgroundColor: Colors.black),
                    child: const Text('Stop SOS', style: TextStyle(color: Colors.white)),
                  ),
                ),
              const SizedBox(height: 30),

              // Video player section
              if (_videoFilePath != null && _videoPlayerController != null)
                Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    children: [
                      Text("SOS Recording", style: Theme.of(context).textTheme.titleLarge),
                      const SizedBox(height: 10),
                      _isVideoPlayerInitialized
                          ? AspectRatio(
                        aspectRatio: _videoPlayerController!.value.aspectRatio,
                        child: VideoPlayer(_videoPlayerController!),
                      )
                          : const CircularProgressIndicator(),
                      const SizedBox(height: 10),
                      if (_isVideoPlayerInitialized)
                        IconButton(
                          iconSize: 48,
                          icon: Icon(
                            _videoPlayerController!.value.isPlaying
                                ? Icons.pause_circle_filled
                                : Icons.play_circle_filled,
                          ),
                          onPressed: () {
                            setState(() {
                              if (_videoPlayerController!.value.isPlaying) {
                                _videoPlayerController!.pause();
                              } else {
                                _videoPlayerController!.play();
                              }
                            });
                          },
                        ),
                    ],
                  ),
                )
              else if (!_sosActive)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16.0),
                  child: Text(
                    "A video will be recorded when you activate SOS. The recording will appear here after you press 'Stop SOS'.",
                    textAlign: TextAlign.center,
                  ),
                ),

              const SizedBox(height: 30),
            ],
          ),
        ),
      ),
    );
  }
}