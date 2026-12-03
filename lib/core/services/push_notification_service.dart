import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:burgess_go/core/providers/service_providers.dart';
import 'package:burgess_go/core/router/app_router.dart';
import 'package:burgess_go/features/auth/controllers/auth_controller.dart';
import 'package:burgess_go/features/inspections/repositories/inspection_repository.dart';

final pushNotificationServiceProvider = Provider(
  (ref) => PushNotificationService(ref),
);

class PushNotificationService {
  final Ref ref;
  final FirebaseMessaging _fcm = FirebaseMessaging.instance;
  bool _isRoutingSetup = false;
  RemoteMessage? _pendingMessage;

  PushNotificationService(this.ref);

  // --- 1. TOKEN & PERMISSION LOGIC ---
  Future<void> initPushNotifications(int userId) async {
    final logger = ref.read(loggingServiceProvider);

    // Flush any cold-start notification that arrived before auth completed
    if (_pendingMessage != null) {
      final messageToRoute = _pendingMessage!;
      _pendingMessage = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _handleNotificationRouting(messageToRoute);
      });
    }

    NotificationSettings settings = await _fcm.requestPermission(
      alert: true,
      badge: true,
      sound: true,
    );

    if (settings.authorizationStatus == AuthorizationStatus.authorized ||
        settings.authorizationStatus == AuthorizationStatus.provisional) {
      logger.info('Push Notifications: User granted permission.');

      // Ensure iOS displays notification banners/sounds even when the app is in the foreground
      await _fcm.setForegroundNotificationPresentationOptions(
        alert: true,
        badge: true,
        sound: true,
      );

      try {
        // On iOS, APNs token registration is asynchronous after permission grant.
        // Wait briefly for the APNs token before requesting the FCM token.
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
          String? apnsToken = await _fcm.getAPNSToken();
          int retries = 0;
          while (apnsToken == null && retries < 5) {
            await Future.delayed(const Duration(seconds: 1));
            apnsToken = await _fcm.getAPNSToken();
            retries++;
          }
          if (apnsToken == null) {
            logger.warning(
              'Push Notifications: APNs token is NULL! iOS cannot receive pushes without an APNs token.',
            );
          } else {
            logger.info('🍏 APNs Token obtained: $apnsToken');
          }
        }

        String? token = await _fcm.getToken();
        if (token != null) {
          logger.info('🔥 FCM Token: $token');
          await _saveTokenToFirestore(userId, token);
        }
      } catch (e) {
        logger.error('Push Notifications: Failed to get FCM token: $e');
      }

      _fcm.onTokenRefresh.listen((newToken) {
        logger.info('🔥 FCM Token Refreshed: $newToken');
        _saveTokenToFirestore(userId, newToken);
      });
    } else {
      logger.info('Push Notifications: User declined permission.');
    }
  }

  Future<void> _saveTokenToFirestore(int userId, String token) async {
    try {
      await FirebaseFirestore.instance
          .collection('user_tokens')
          .doc(userId.toString())
          .set({
            'tokens': FieldValue.arrayUnion([token]),
            'lastUpdated': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));

      ref
          .read(loggingServiceProvider)
          .info('✅ Token saved to Firestore for User $userId');
    } catch (e) {
      ref
          .read(loggingServiceProvider)
          .error('Failed to save token to Firestore: $e');
    }
  }

  // --- 2. ROUTING LOGIC ---
  Future<void> setupRouting([GoRouter? _]) async {
    if (_isRoutingSetup) return;
    _isRoutingSetup = true;

    // Handle taps when the app is completely closed (Terminated)
    RemoteMessage? initialMessage = await _fcm.getInitialMessage();
    if (initialMessage != null) {
      await _handleNotificationRouting(initialMessage);
    }

    // Handle taps when the app is in the background (Minimized)
    FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
      _handleNotificationRouting(message);
    });

    // Handle foreground messages
    FirebaseMessaging.onMessage.listen((RemoteMessage message) {
      final logger = ref.read(loggingServiceProvider);
      logger.info(
        '📩 Foreground Push Received! Title: ${message.notification?.title}, Body: ${message.notification?.body}, Data: ${message.data}',
      );
    });
  }

  Future<void> _handleNotificationRouting(RemoteMessage message) async {
    final logger = ref.read(loggingServiceProvider);
    final authState = ref.read(authControllerProvider);

    // If auth is still initializing or the user is not yet logged in,
    // defer routing until AuthController.loadUser() completes.
    if (authState.isInitializing || authState.user == null) {
      logger.info(
        'Push Notifications: Deferring notification routing until user session is ready.',
      );
      _pendingMessage = message;
      return;
    }

    final data = message.data;
    final String? type = data['type']?.toString();
    final String? inspectionIdStr = data['inspectionId']?.toString();
    String? locationIdStr = data['locationId']?.toString();
    String? inspectionType = data['inspectionType']?.toString();

    if (inspectionIdStr == null || inspectionIdStr.isEmpty) return;

    // Resolve locationId (and inspectionType) from Firestore if not already in the push payload
    if (locationIdStr == null ||
        locationIdStr.isEmpty ||
        (type == 'chat_message' &&
            (inspectionType == null || inspectionType.isEmpty))) {
      final parsedInspectionId = int.tryParse(inspectionIdStr);
      if (parsedInspectionId != null) {
        try {
          final inspection = await ref
              .read(inspectionRepositoryProvider)
              .getInspection(parsedInspectionId);
          if (inspection != null) {
            if (inspection.locationId != null) {
              locationIdStr = inspection.locationId.toString();
            }
            if (inspection.inspectionType != null &&
                inspection.inspectionType!.isNotEmpty) {
              inspectionType = inspection.inspectionType;
            }
          }
        } catch (e) {
          logger.error(
            'Push Notifications: Failed to lookup inspection $inspectionIdStr for routing: $e',
          );
        }
      }
    }

    // Always read the current active GoRouter instance from Riverpod
    final router = ref.read(goRouterProvider);

    if (locationIdStr != null && locationIdStr.isNotEmpty) {
      if (type == 'chat_message') {
        final uri = Uri(
          path: '/locations/$locationIdStr',
          queryParameters: {
            'openChatInspectionId': inspectionIdStr,
            if (inspectionType != null && inspectionType.isNotEmpty)
              'inspectionType': inspectionType,
          },
        );
        logger.info('Push Notifications: Routing to $uri');
        router.push(uri.toString());
      } else {
        logger.info('Push Notifications: Routing to /locations/$locationIdStr');
        router.push('/locations/$locationIdStr');
      }
    } else {
      // Fallback if locationId could not be resolved
      logger.warning(
        'Push Notifications: Could not resolve locationId for inspection $inspectionIdStr; falling back to /inspection/$inspectionIdStr',
      );
      router.push('/inspection/$inspectionIdStr');
    }
  }
}
