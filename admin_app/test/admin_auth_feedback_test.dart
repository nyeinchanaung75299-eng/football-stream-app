import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:football_admin/services/admin_auth_feedback.dart';

void main() {
  test('distinguishes a sign-in gateway timeout from invalid credentials', () {
    const timeout = AuthException('timeout', statusCode: '504');
    const invalid = AuthException(
      'bad credentials',
      statusCode: '400',
      code: 'invalid_credentials',
    );

    expect(adminAuthHttpStatus(timeout), 504);
    expect(classifySignInError(timeout), AdminSignInIssue.unavailable);
    expect(classifySignInError(invalid), AdminSignInIssue.invalidCredentials);
    expect(
      classifySignInError(ClientException('connection failed')),
      AdminSignInIssue.unavailable,
    );
  });

  test('only retries transient errors during Admin access checks', () {
    expect(isTransientAdminAuthError(TimeoutException('slow')), isTrue);
    expect(
      isTransientAdminAuthError(
        const PostgrestException(message: 'pool timeout', code: 'PGRST003'),
      ),
      isTrue,
    );
    expect(
      isTransientAdminAuthError(
        const PostgrestException(message: 'permission denied', code: '42501'),
      ),
      isFalse,
    );
  });
}
