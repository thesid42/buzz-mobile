import 'dart:convert';
import 'package:buzz/features/channels/channel_sections/channel_sections_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const local = ChannelSectionStore(
    sections: [ChannelSection(id: 'phone', name: 'Phone', order: 0)],
  );
  test('undo only replaces signed fields still present on the peer', () {
    const signed = ChannelSectionStore(
      sections: [
        ChannelSection(id: 'phone', name: 'Ops', icon: '🎨', order: 1),
        ChannelSection(id: 'new', name: 'Draft', order: 0),
      ],
      assignments: {'chat': 'phone'},
    );
    const peer = ChannelSectionStore(
      sections: [
        ChannelSection(id: 'phone', name: 'Team', icon: '🎨', order: 1),
        ChannelSection(id: 'new', name: 'Draft', order: 0),
      ],
      assignments: {'chat': 'new'},
    );
    const edited = ChannelSectionStore(
      sections: [
        ChannelSection(id: 'phone', name: 'Phone', order: 0),
        ChannelSection(id: 'new', name: 'Plans', order: 1),
      ],
    );
    final merged = edited.applyLocalEdits(local, peer, submitted: signed);
    expect(merged.sections.first.name, 'Team');
    expect(merged.sections.first.icon, isNull);
    expect(merged.sections.last.name, 'Plans');
    expect(merged.sections.map((s) => s.order), [0, 1]);
    expect(merged.assignments, {'chat': 'new'});
  });

  test('a missing write still needs to publish the fields the phone kept', () {
    const signed = ChannelSectionStore(
      sections: [
        ChannelSection(id: 'phone', name: 'Ops', icon: '🎨', order: 0),
      ],
    );
    const edited = ChannelSectionStore(
      sections: [
        ChannelSection(id: 'phone', name: 'Phone', icon: '🎨', order: 0),
      ],
    );
    const peer = ChannelSectionStore(
      sections: [ChannelSection(id: 'phone', name: 'Team', order: 0)],
    );
    final merged = edited.applyLocalEdits(local, peer, submitted: signed);
    expect(merged.sections.single.name, 'Team');
    expect(merged.sections.single.icon, '🎨');
  });

  test(
    'concurrent creations get distinct positions across repeated merges',
    () {
      const desktop = ChannelSectionStore(
        sections: [ChannelSection(id: 'pc', name: 'Desktop', order: 0)],
      );
      const base = ChannelSectionStore();
      final merged = local.applyLocalEdits(base, desktop);
      expect(merged.sections.map((s) => s.order), [0, 1]);
      expect(local.applyLocalEdits(base, merged).toJson(), merged.toJson());
    },
  );

  test(
    'a malformed pending base preserves the visible store and ignores its journal',
    () async {
      SharedPreferences.setMockInitialValues({
        channelSectionsKey('me', 'https://relay.example'): jsonEncode({
          ...local.toJson(),
          'pending_base': {'version': 1, 'sections': 'bad'},
          'submitted': {'event_id': 'invalid'},
        }),
      });
      final cache = ChannelSectionsStorage(
        await SharedPreferences.getInstance(),
      ).readWithPending('me', 'https://relay.example');
      expect(cache.store.toJson(), local.toJson());
      expect(cache.pendingBase, isNull);
      expect(cache.submitted, isNull);
    },
  );

  group('ChannelSection icon', () {
    test('round-trips through fromJson and toJson', () {
      const original = ChannelSection(
        id: 'section-1',
        name: 'Friends',
        icon: ':party_parrot:',
        order: 0,
      );

      final roundTrip = ChannelSection.fromJson(original.toJson());

      expect(roundTrip.icon, ':party_parrot:');
      expect(roundTrip.toJson(), original.toJson());
    });

    test('missing icon remains absent', () {
      final section = ChannelSection.fromJson({
        'id': 'section-1',
        'name': 'Friends',
        'order': 0,
      });

      expect(section.icon, isNull);
      expect(section.toJson(), isNot(contains('icon')));
    });

    test('empty icon round-trips', () {
      final section = ChannelSection.fromJson({
        'id': 'section-1',
        'name': 'Friends',
        'icon': '',
        'order': 0,
      });

      expect(section.icon, isEmpty);
      expect(section.toJson()['icon'], '');
    });
  });

  test('identity-wide groups from before relay scoping are dropped', () async {
    SharedPreferences.setMockInitialValues({
      legacyChannelSectionsKey('pk'):
          '{"version":1,"sections":[{"id":"s","name":"Other","order":0}],'
          '"assignments":{}}',
    });
    final prefs = await SharedPreferences.getInstance();

    final store = ChannelSectionsStorage(
      prefs,
    ).read('pk', 'https://relay.example');

    expect(store.sections, isEmpty);
    expect(prefs.containsKey(legacyChannelSectionsKey('pk')), isFalse);
  });
}
