import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Firebase client options. Keep in sync with
/// `firebase/google-services.json` (Android) when the Firebase project
/// changes; rotate by replacing both together (A-79).
class AdminIdentity {
  static const firebaseEnabled = bool.fromEnvironment('NCA_FIREBASE_ADMIN_AUTH');

  static Future<void> initialize() async {
    if (!firebaseEnabled || Firebase.apps.isNotEmpty) return;
    if (!kIsWeb && defaultTargetPlatform != TargetPlatform.android) {
      throw UnsupportedError('Firebase Admin authentication requires Web or Android.');
    }
    await Firebase.initializeApp(
      options: FirebaseOptions(
        apiKey: kIsWeb
            ? 'AIzaSyAhcz2JPiTuu_G6vy-pXAsn6er4C0DDJ8Q'
            : 'AIzaSyAfSYETAofHzU2nOgX7jEYw9Z-qIM8S9V0',
        appId: kIsWeb
            ? '1:218156804573:web:a9c680b35e0ae3aa286e34'
            : '1:218156804573:android:2922268c24012f64286e34',
        projectId: 'nca-admin',
        messagingSenderId: '218156804573',
        authDomain: kIsWeb ? 'nca-admin.firebaseapp.com' : null,
      ),
    );
  }

  static String? get userId => firebaseEnabled
      ? FirebaseAuth.instance.currentUser?.uid
      : Supabase.instance.client.auth.currentUser?.id;

  static Stream<String?>? _identityChanges;
  static Stream<String?> get identityChanges => _identityChanges ??=
      (firebaseEnabled
              ? FirebaseAuth.instance
                  .authStateChanges()
                  .map((user) => user?.uid)
              : Supabase.instance.client.auth.onAuthStateChange.map(
                  (state) => state.event == AuthChangeEvent.signedOut
                      ? null
                      : Supabase
                          .instance.client.auth.currentSession?.user.id,
                ))
          .asBroadcastStream();

  static Future<void> resetPassword(String email) => firebaseEnabled
      ? FirebaseAuth.instance.sendPasswordResetEmail(email: email)
      : Supabase.instance.client.auth.resetPasswordForEmail(email);

  static Future<String?> accessToken({bool refresh = false}) async {
    if (firebaseEnabled) {
      return await FirebaseAuth.instance.currentUser?.getIdToken(refresh);
    }
    final auth = Supabase.instance.client.auth;
    if (!refresh) return auth.currentSession?.accessToken;
    return (await auth.refreshSession()).session?.accessToken;
  }

  static Future<void> signIn(String email, String password) async {
    if (firebaseEnabled) {
      try {
        await FirebaseAuth.instance.signInWithEmailAndPassword(
          email: email, password: password,
        );
      } on FirebaseAuthException catch (error) {
        final code = switch (error.code) {
          'invalid-credential' || 'wrong-password' || 'user-not-found' ||
          'invalid-email' => 'invalid_credentials',
          'too-many-requests' => 'over_request_rate_limit',
          _ => null,
        };
        if (error.code == 'network-request-failed') {
          throw const AuthException('Authentication unavailable', statusCode: '503');
        }
        throw AuthException('Authentication failed', code: code);
      }
      return;
    }
    await Supabase.instance.client.auth.signInWithPassword(
      email: email, password: password,
    );
  }

  static Future<void> signOut() => firebaseEnabled
      ? FirebaseAuth.instance.signOut()
      : Supabase.instance.client.auth.signOut();

  static Future<bool> isAdmin(String id) async {
    if (firebaseEnabled) {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null || user.uid != id) return false;
      final token = await user.getIdTokenResult();
      bool hasAdminClaim(IdTokenResult result) =>
          result.claims?['nca_admin'] == true &&
          result.claims?['role'] == 'authenticated';
      final allowed = hasAdminClaim(token) ||
          hasAdminClaim(await user.getIdTokenResult(true));
      return allowed && FirebaseAuth.instance.currentUser?.uid == id;
    }
    final profile = await Supabase.instance.client.from('profiles')
        .select('role')
        .eq('id', id)
        .maybeSingle();
    return profile?['role'] == 'admin';
  }
}
