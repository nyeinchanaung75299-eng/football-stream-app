const connectedChannelProviders = <int, String>{
  1: 'Darkbyte Provider 1',
  2: 'Darkbyte Provider 2',
  3: 'Darkbyte Provider 3',
  4: 'Darkbyte Provider 4',
  5: 'Darkbyte Provider 5',
  6: 'Darkbyte Provider 6',
  9: 'SM IPTV',
  10: 'Allrounder Live',
  11: 'SM Sports Data',
  12: 'DudeTV',
  13: 'CFY',
  14: 'SportLive18 NNN',
  15: 'Added GitHub sources',
};

/// Providers whose upstream is gone; hidden from pickers, but existing
/// rows still resolve to a name (A-90).
const disabledConnectedChannelProviders = <int>{12}; // DudeTV

Map<int, String> get visibleConnectedChannelProviders => {
      for (final e in connectedChannelProviders.entries)
        if (!disabledConnectedChannelProviders.contains(e.key)) e.key: e.value,
    };

String connectedChannelProviderName(Object? value) =>
    connectedChannelProviders[(value as num?)?.toInt()] ??
    'Unknown provider';
