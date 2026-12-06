import 'dart:async';

import 'package:http/http.dart' show ClientException;
import 'package:supabase_flutter/supabase_flutter.dart';

enum AdminSignInIssue {
  invalidCredentials('The email or password is incorrect.'),
  emailUnconfirmed('Confirm your email before signing in.'),
  busy('Too many attempts. Wait a moment and try again.'),
  unavailable('The sign-in server did not respond. Try again.'),
  unexpected('Sign-in could not be completed. Try again.');

  const AdminSignInIssue(this.message);
  final String message;
}

int? adminAuthHttpStatus(Object error) {
  final code = switch (error) {
    AuthException(:final statusCode) => statusCode,
    PostgrestException(:final code) => code,
    _ => null,
  };
  final status = int.tryParse(code ?? '');
  return status != null && status >= 100 && status <= 599 ? status : null;
}

bool isTransientAdminAuthError(Object error) {
  final status = adminAuthHttpStatus(error);
  if (status != null) return status == 408 || status >= 500;
  if (error is PostgrestException) {
    return const {
      'PGRST000',
      'PGRST001',
      'PGRST002',
      'PGRST003',
    }.contains(error.code);
  }
  return error is TimeoutException ||
      error is ClientException ||
      error is AuthRetryableFetchException;
}

AdminSignInIssue classifySignInError(Object error) {
  if (adminAuthHttpStatus(error) == 429) return AdminSignInIssue.busy;
  if (isTransientAdminAuthError(error)) return AdminSignInIssue.unavailable;
  if (error is AuthException) {
    switch (error.code) {
      case 'invalid_credentials':
        return AdminSignInIssue.invalidCredentials;
      case 'email_not_confirmed':
        return AdminSignInIssue.emailUnconfirmed;
      case 'over_request_rate_limit':
        return AdminSignInIssue.busy;
    }
  }
  return AdminSignInIssue.unexpected;
}
