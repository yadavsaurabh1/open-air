/// Android sends app traffic to a SOCKS port with site names, so the names never pass the DNS fix.
/// This Xray looks them up through it, then hands the addresses to the split proxy (or straight
/// out when the split proxy is off).
Map<String, dynamic> frontConfig({required int port, required int dnsPort, int? proxyPort}) {
  const ipv4 = {'domainStrategy': 'UseIPv4'};
  return {
    'log': {'loglevel': 'warning'},
    'dns': {
      'servers': [
        {'address': '127.0.0.1', 'port': dnsPort},
      ],
      'queryStrategy': 'UseIPv4',
    },
    'inbounds': [
      {
        'tag': 'socks',
        'listen': '127.0.0.1',
        'port': port,
        'protocol': 'socks',
        'settings': {'udp': true},
      },
    ],
    'outbounds': [
      {
        'tag': 'out',
        'protocol': 'freedom',
        'streamSettings': {
          'sockopt': {...ipv4, if (proxyPort != null) 'dialerProxy': 'split'},
        },
      },
      {
        'tag': 'udp',
        'protocol': 'freedom',
        'streamSettings': {'sockopt': ipv4},
      },
      if (proxyPort != null)
        {
          'tag': 'split',
          'protocol': 'socks',
          'settings': {
            'servers': [
              {'address': '127.0.0.1', 'port': proxyPort},
            ],
          },
        },
    ],
    'routing': {
      'rules': [
        {'type': 'field', 'network': 'udp', 'outboundTag': 'udp'},
      ],
    },
  };
}
