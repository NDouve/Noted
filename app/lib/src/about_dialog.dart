// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:noted_auth/noted_auth.dart' show AuthState;
import 'package:noted_canvas/noted_canvas.dart' show NotedMetrics;

import 'microsoft_account.dart';
import 'onedrive_section.dart';
import 'onedrive_sync.dart' show OneDriveScope;
import 'webdav_section.dart';
import 'webdav_sync.dart' show WebDavScope;

/// "About Noted". Offered in a build that has a client id or a WebDAV
/// controller (the WebDAV section lives here).
Future<void> showAboutNoted(BuildContext context) =>
    showDialog<void>(context: context, builder: (context) => const AboutNotedDialog());

/// Settings, Accounts: the Microsoft sign-in and, once signed in, the OneDrive
/// section. Google sign-in has no UI in this build.
Future<void> showAccounts(BuildContext context, MicrosoftAccount microsoft) =>
    showDialog<void>(context: context, builder: (context) => AccountsDialog(microsoft: microsoft));

class AboutNotedDialog extends StatelessWidget {
  const AboutNotedDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return AlertDialog(
      title: const Text('About Noted'),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                key: const ValueKey('about-line'),
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text('Noted, an open-source notebook', style: text.bodyMedium),
              ),
              // Mobile builds only: the controller is null elsewhere.
              if (WebDavScope.maybeOf(context) != null) WebDavSection(sync: WebDavScope.maybeOf(context)!),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('about-close'),
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

class AccountsDialog extends StatelessWidget {
  const AccountsDialog({super.key, required this.microsoft});

  final MicrosoftAccount microsoft;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const ValueKey('accounts-dialog'),
      title: const Text('Accounts'),
      content: SizedBox(
        width: 380,
        child: ListenableBuilder(
          listenable: microsoft,
          builder: (context, _) => SingleChildScrollView(child: MicrosoftSection(microsoft: microsoft)),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('accounts-close'),
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

class MicrosoftSection extends StatelessWidget {
  const MicrosoftSection({super.key, required this.microsoft});
  final MicrosoftAccount microsoft;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final m = NotedMetrics.of(context);
    final state = microsoft.state;
    final status = switch (state) {
      AuthState.signedOut => 'Signed out',
      AuthState.signedIn => 'Signed in as ${microsoft.displayName ?? 'your Microsoft account'}',
      AuthState.signInAgain => 'Session expired',
    };
    final busy = microsoft.busy;
    return Column(
      key: const ValueKey('ms-section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Microsoft account', style: theme.textTheme.titleSmall),
        SizedBox(height: m.space1),
        Text(
          busy ? 'Waiting for the browser…' : status,
          key: const ValueKey('ms-status'),
          style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
        if (state == AuthState.signInAgain && !busy)
          Padding(
            padding: EdgeInsets.only(top: m.space1),
            child: Text(
              'Microsoft needs you to sign in again.',
              key: const ValueKey('ms-sign-in-again-note'),
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
        if (microsoft.error != null)
          Padding(
            padding: EdgeInsets.only(top: m.space2),
            child: Text(
              microsoft.error!,
              key: const ValueKey('ms-error'),
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
            ),
          ),
        SizedBox(height: m.space3),
        Row(
          children: [
            if (state != AuthState.signedIn)
              FilledButton(
                key: const ValueKey('ms-sign-in'),
                onPressed: busy ? null : () => unawaited(microsoft.signIn()),
                child: Text(state == AuthState.signInAgain ? 'Sign in again' : 'Sign in'),
              ),
            if (state != AuthState.signedOut) ...[
              if (state != AuthState.signedIn) SizedBox(width: m.space2),
              OutlinedButton(
                key: const ValueKey('ms-sign-out'),
                onPressed: busy ? null : () => unawaited(microsoft.signOut()),
                child: const Text('Sign out'),
              ),
            ],
          ],
        ),
        // Mobile builds only: the controller is null elsewhere.
        if (state == AuthState.signedIn && OneDriveScope.maybeOf(context) != null)
          OneDriveSection(sync: OneDriveScope.maybeOf(context)!),
      ],
    );
  }
}
