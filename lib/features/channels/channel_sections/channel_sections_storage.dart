import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../../shared/theme/community_theme_preference.dart';

/// Groups belong to one community, so the cache is keyed by relay as well as
/// identity. One identity can be paired with several communities.
String channelSectionsKey(String pubkey, String relayUrl) =>
    'buzz.channel-sections.v1:$pubkey:${Uri.encodeComponent(normalizeCommunityRelayUrl(relayUrl))}';

/// The earlier key, shared by every community of the identity.
String legacyChannelSectionsKey(String pubkey) =>
    'buzz.channel-sections.v1:$pubkey';

class ChannelSection {
  final String id;
  final String name;
  final String? icon;
  final int order;

  const ChannelSection({
    required this.id,
    required this.name,
    this.icon,
    required this.order,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    if (icon != null) 'icon': icon,
    'order': order,
  };

  factory ChannelSection.fromJson(Map<String, dynamic> json) => ChannelSection(
    id: json['id'] as String,
    name: json['name'] as String,
    icon: json['icon'] is String ? json['icon'] as String : null,
    order: json['order'] as int,
  );
}

class ChannelSectionStore {
  final int version;
  final List<ChannelSection> sections;
  final Map<String, String> assignments;

  const ChannelSectionStore({
    this.version = 1,
    this.sections = const [],
    this.assignments = const {},
  });

  Map<String, dynamic> toJson() => {
    'version': version,
    'sections': sections.map((s) => s.toJson()).toList(),
    'assignments': assignments,
  };

  factory ChannelSectionStore.fromJson(Map<String, dynamic> json) {
    final rawSections = json['sections'];
    final sections = <ChannelSection>[];
    if (rawSections is List) {
      for (final entry in rawSections) {
        if (entry is Map<String, dynamic> &&
            entry['id'] is String &&
            entry['name'] is String &&
            entry['order'] is int) {
          sections.add(ChannelSection.fromJson(entry));
        }
      }
    }

    final rawAssignments = json['assignments'];
    final assignments = <String, String>{};
    if (rawAssignments is Map) {
      for (final entry in rawAssignments.entries) {
        if (entry.key is String && entry.value is String) {
          assignments[entry.key as String] = entry.value as String;
        }
      }
    }

    // Strip assignments referencing sections that don't exist.
    final sectionIds = {for (final s in sections) s.id};
    assignments.removeWhere((_, sectionId) => !sectionIds.contains(sectionId));

    return ChannelSectionStore(
      version: 1,
      sections: sections,
      assignments: assignments,
    );
  }

  /// Applies fields edited since [base] to the current relay snapshot.
  ChannelSectionStore applyLocalEdits(
    ChannelSectionStore base,
    ChannelSectionStore remote, {
    ChannelSectionStore? submitted,
  }) {
    // An undo can restore the original value. Replay it only where the
    // peer still carries the signed value, preserving independent peer edits.
    bool changed<T>(T local, T original, T? signed, T? incoming) =>
        local != original ||
        (submitted != null && incoming == signed && local != signed);

    final sent = {
      if (submitted != null)
        for (final row in submitted.sections) row.id: row,
    };
    final before = {for (final section in base.sections) section.id: section};
    final local = {for (final section in sections) section.id: section};
    final merged = {for (final section in remote.sections) section.id: section};
    for (final id in {...before.keys, ...sent.keys}) {
      if (!local.containsKey(id)) merged.remove(id);
    }
    final usedOrders = {for (final row in merged.values) row.order};
    var nextOrder = usedOrders.isEmpty
        ? 0
        : usedOrders.reduce((a, b) => a > b ? a : b) + 1;
    for (final edited in sections) {
      final signed = sent[edited.id];
      // A section created in flight can also be edited before its echo.
      final previous =
          before[edited.id] ?? (merged.containsKey(edited.id) ? signed : null);
      if (previous == null) {
        if (merged.containsKey(edited.id)) continue;
        final order = usedOrders.contains(edited.order)
            ? nextOrder
            : edited.order;
        usedOrders.add(order);
        if (order >= nextOrder) nextOrder = order + 1;
        merged[edited.id] = ChannelSection(
          id: edited.id,
          name: edited.name,
          icon: edited.icon,
          order: order,
        );
        continue;
      }
      final current = merged[edited.id] ?? previous;
      final nameChanged = changed(
        edited.name,
        previous.name,
        signed?.name,
        current.name,
      );
      final iconChanged = changed(
        edited.icon,
        previous.icon,
        signed?.icon,
        current.icon,
      );
      final orderChanged = changed(
        edited.order,
        previous.order,
        signed?.order,
        current.order,
      );
      if (!(nameChanged || iconChanged || orderChanged)) continue;
      merged[edited.id] = ChannelSection(
        id: edited.id,
        name: nameChanged ? edited.name : current.name,
        icon: iconChanged ? edited.icon : current.icon,
        order: orderChanged ? edited.order : current.order,
      );
    }

    final mergedAssignments = Map<String, String>.of(remote.assignments);
    for (final channel in {
      ...base.assignments.keys,
      ...assignments.keys,
      ...?submitted?.assignments.keys,
    }) {
      final section = assignments[channel];
      if (!changed(
        section,
        base.assignments[channel],
        submitted?.assignments[channel],
        remote.assignments[channel],
      )) {
        continue;
      }
      if (section == null) {
        mergedAssignments.remove(channel);
      } else {
        mergedAssignments[channel] = section;
      }
    }
    mergedAssignments.removeWhere((_, section) => !merged.containsKey(section));
    return ChannelSectionStore(
      sections: merged.values.toList(),
      assignments: mergedAssignments,
    );
  }
}

/// A signed write can reach the relay even when its OK never reaches us.
typedef SectionSubmission = ({
  String eventId,
  int createdAt,
  ChannelSectionStore store,
});

typedef WorkspaceHead = ({String plaintext, int createdAt, String eventId});

class ChannelSectionsStorage {
  final SharedPreferences _prefs;

  ChannelSectionsStorage(this._prefs);

  ChannelSectionStore read(String pubkey, String relayUrl) =>
      readWithPending(pubkey, relayUrl).store;

  /// The cached store and its pre-edit base are persisted in the same record.
  ({
    ChannelSectionStore store,
    ChannelSectionStore? pendingBase,
    SectionSubmission? submitted,
  })
  readWithPending(String pubkey, String relayUrl) {
    // The shared entry may hold another community's groups, and the relay
    // copy is authoritative, so drop it rather than let one community claim it.
    _prefs.remove(legacyChannelSectionsKey(pubkey));
    final raw = _prefs.getString(channelSectionsKey(pubkey, relayUrl));
    const empty = (
      store: ChannelSectionStore(),
      pendingBase: null,
      submitted: null,
    );
    if (raw == null || raw.isEmpty) return empty;

    try {
      final parsed = jsonDecode(raw);
      if (parsed is! Map<String, dynamic> || parsed['version'] != 1) {
        return empty;
      }
      final pending = parsed['pending_base'];
      final base =
          pending is Map<String, dynamic> &&
              pending['version'] == 1 &&
              pending['sections'] is List &&
              pending['assignments'] is Map
          ? ChannelSectionStore.fromJson(pending)
          : null;
      SectionSubmission? submitted;
      if (parsed['submitted']
          case {
            'event_id': final String eventId,
            'created_at': final int createdAt,
            'store': final Map<String, dynamic> snapshot,
          }
          when base != null &&
              eventId.length == 64 &&
              createdAt > 0 &&
              snapshot['version'] == 1 &&
              snapshot['sections'] is List &&
              snapshot['assignments'] is Map) {
        submitted = (
          eventId: eventId,
          createdAt: createdAt,
          store: ChannelSectionStore.fromJson(snapshot),
        );
      }
      return (
        store: ChannelSectionStore.fromJson(parsed),
        pendingBase: base,
        submitted: submitted,
      );
    } catch (_) {
      return empty;
    }
  }

  /// The last readable unified layout head, so a cold start renders the
  /// desktop layout before the relay answers.
  WorkspaceHead? readWorkspace(String pubkey, String relayUrl) {
    final raw = _prefs.getString(_workspaceKey(pubkey, relayUrl));
    if (raw == null) return null;
    try {
      final parsed = jsonDecode(raw);
      if (parsed case {
        'plaintext': final String plaintext,
        'createdAt': final int createdAt,
        'eventId': final String eventId,
      }) {
        return (plaintext: plaintext, createdAt: createdAt, eventId: eventId);
      }
    } on FormatException {
      // Fall through: the relay head replaces an unreadable cache.
    }
    return null;
  }

  void writeWorkspace(String pubkey, String relayUrl, WorkspaceHead head) {
    _prefs.setString(
      _workspaceKey(pubkey, relayUrl),
      jsonEncode({
        'plaintext': head.plaintext,
        'createdAt': head.createdAt,
        'eventId': head.eventId,
      }),
    );
  }

  String _workspaceKey(String pubkey, String relayUrl) =>
      '${channelSectionsKey(pubkey, relayUrl)}:workspaces';

  Future<bool> write(
    String pubkey,
    String relayUrl,
    ChannelSectionStore store, {
    ChannelSectionStore? pendingBase,
    SectionSubmission? submitted,
  }) {
    return _prefs.setString(
      channelSectionsKey(pubkey, relayUrl),
      jsonEncode({
        ...store.toJson(),
        if (pendingBase != null) 'pending_base': pendingBase.toJson(),
        if (pendingBase != null && submitted != null)
          'submitted': {
            'event_id': submitted.eventId,
            'created_at': submitted.createdAt,
            'store': submitted.store.toJson(),
          },
      }),
    );
  }
}
