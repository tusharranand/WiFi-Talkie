import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  runApp(const NetworkDetailsApp());
}

class NetworkDetailsApp extends StatelessWidget {
  const NetworkDetailsApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Wi-Fi Talkie',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
        useMaterial3: true,
      ),
      home: const NetworkDetailsPage(),
    );
  }
}

class NetworkDetailsPage extends StatefulWidget {
  const NetworkDetailsPage({super.key});

  @override
  State<NetworkDetailsPage> createState() => _NetworkDetailsPageState();
}

class _NetworkDetailsPageState extends State<NetworkDetailsPage> {
  final Connectivity _connectivity = Connectivity();
  final SameAppDiscovery _discovery = SameAppDiscovery();
  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();
  final NetworkInfo _networkInfo = NetworkInfo();
  static const _defaultDisplayName = 'Android device';

  NetworkDetails? _details;
  List<NetworkDevice> _devices = [];
  String _displayName = _defaultDisplayName;
  Object? _error;
  Object? _scanError;
  String? _scanScope;
  bool _isLoading = true;
  bool _isScanning = false;
  final Set<String> _selectedDeviceIps = {};
  late final Future<void> _notificationsReady;

  @override
  void initState() {
    super.initState();
    _discovery.onMessage = _handleIncomingMessage;
    _notificationsReady = _initializeNotifications();
    _loadDisplayName();
    _loadDetails();
  }

  Future<void> _initializeNotifications() async {
    try {
      const settings = InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      );
      await _notifications.initialize(settings: settings);
      await _notifications
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.requestNotificationsPermission();
    } catch (_) {
      // Notification plugins are unavailable in non-Android test platforms.
    }
  }

  void _handleIncomingMessage(String senderName, String message) {
    unawaited(_showIncomingNotification(senderName, message));
  }

  Future<void> _showIncomingNotification(
    String senderName,
    String message,
  ) async {
    await _notificationsReady;
    const androidDetails = AndroidNotificationDetails(
      'network_messages',
      'Network messages',
      channelDescription: 'Messages received from devices on the same Wi-Fi',
      importance: Importance.high,
      priority: Priority.high,
    );
    try {
      await _notifications.show(
        id: DateTime.now().millisecondsSinceEpoch.remainder(1 << 31),
        title: 'Message from $senderName',
        body: message,
        notificationDetails: const NotificationDetails(android: androidDetails),
      );
    } catch (_) {
      // Ignore notification failures when the platform cannot show them.
    }
  }

  Future<void> _loadDisplayName() async {
    final preferences = await SharedPreferences.getInstance();
    final name = preferences.getString('display_name');
    if (!mounted || name == null || name.isEmpty) return;
    setState(() => _displayName = name);
    if (_details?.isWifi == true && _details?.wifiIp != null) {
      unawaited(
        _discovery.start(localIp: _details!.wifiIp!, deviceName: _displayName),
      );
    }
  }

  Future<void> _editDisplayName() async {
    final name = await showDialog<String>(
      context: context,
      builder: (context) => _DisplayNameDialog(initialName: _displayName),
    );
    final trimmedName = name?.trim();
    if (!mounted || trimmedName == null || trimmedName.isEmpty) return;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString('display_name', trimmedName);
    setState(() => _displayName = trimmedName);
    if (_details?.isWifi == true && _details?.wifiIp != null) {
      unawaited(
        _discovery.start(localIp: _details!.wifiIp!, deviceName: _displayName),
      );
    }
  }

  Future<void> _loadDetails() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final results = await Future.wait<Object?>([
        _connectivity.checkConnectivity(),
        _networkInfo.getWifiIP(),
        _networkInfo.getWifiIPv6(),
        _networkInfo.getWifiSubmask(),
        _networkInfo.getWifiBroadcast(),
        _networkInfo.getWifiGatewayIP(),
      ]);

      final details = NetworkDetails(
        connection: _connectionLabel(results[0] as List<ConnectivityResult>),
        wifiIp: results[1] as String?,
        wifiIpv6: results[2] as String?,
        subnetMask: results[3] as String?,
        broadcast: results[4] as String?,
        gateway: results[5] as String?,
      );

      if (!mounted) return;
      setState(() {
        _details = details;
        _devices = [];
        _selectedDeviceIps.clear();
        _scanError = null;
        _scanScope = null;
        _isLoading = false;
      });
      if (details.isWifi && details.wifiIp != null) {
        unawaited(
          _discovery.start(localIp: details.wifiIp!, deviceName: _displayName),
        );
      } else {
        _discovery.stop();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _isLoading = false;
      });
    }
  }

  Future<void> _scanNetwork() async {
    final details = _details;
    if (details == null ||
        !details.isWifi ||
        details.wifiIp == null ||
        details.subnetMask == null) {
      return;
    }

    setState(() {
      _isScanning = true;
      _scanError = null;
      _devices = [];
    });

    try {
      final appDevicesFuture = _discovery.discover(
        localIp: details.wifiIp!,
        broadcastAddress: details.broadcast,
        subnetMask: details.subnetMask,
        deviceName: _displayName,
      );
      final networkDevicesFuture = NetworkScanner().scan(
        ipAddress: details.wifiIp!,
        subnetMask: details.subnetMask!,
      );
      final results = await Future.wait([
        appDevicesFuture,
        networkDevicesFuture,
      ]);
      final appDevices = results[0] as SameAppScanResult;
      final networkDevices = results[1] as NetworkScanResult;
      final appByIp = {
        for (final device in appDevices.devices) device.ipAddress: device,
      };
      final mergedDevices = networkDevices.devices.map((device) {
        final appDevice = appByIp[device.ipAddress];
        return device.copyWith(appDeviceName: appDevice?.deviceName);
      }).toList();
      for (final appDevice in appDevices.devices) {
        if (mergedDevices.every(
          (device) => device.ipAddress != appDevice.ipAddress,
        )) {
          mergedDevices.add(
            NetworkDevice(
              ipAddress: appDevice.ipAddress,
              port: SameAppDiscovery.port,
              appDeviceName: appDevice.deviceName,
            ),
          );
        }
      }
      if (!mounted) return;
      setState(() {
        _devices = mergedDevices;
        _selectedDeviceIps.removeWhere(
          (ip) => !mergedDevices.any(
            (device) => device.ipAddress == ip && device.usesThisApp,
          ),
        );
        _scanScope = networkDevices.scope;
        _isScanning = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _scanError = error;
        _scanScope = null;
        _isScanning = false;
      });
    }
  }

  Future<void> _sendMessage() async {
    final recipients = _devices
        .where(
          (device) =>
              device.usesThisApp &&
              _selectedDeviceIps.contains(device.ipAddress),
        )
        .toList();
    if (recipients.isEmpty) return;

    final message = await showDialog<String>(
      context: context,
      builder: (context) => _MessageDialog(recipientCount: recipients.length),
    );
    final trimmedMessage = message?.trim();
    if (!mounted || trimmedMessage == null || trimmedMessage.isEmpty) return;

    _discovery.sendMessage(
      recipients.map((device) => device.ipAddress),
      trimmedMessage,
    );
    setState(() => _selectedDeviceIps.clear());
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Message sent to ${recipients.length} device(s).'),
      ),
    );
  }

  String _connectionLabel(List<ConnectivityResult> results) {
    if (results.isEmpty || results.contains(ConnectivityResult.none)) {
      return 'No connection';
    }

    return results
        .map((result) {
          return switch (result) {
            ConnectivityResult.wifi => 'Wi-Fi',
            ConnectivityResult.mobile => 'Mobile data',
            ConnectivityResult.ethernet => 'Ethernet',
            ConnectivityResult.bluetooth => 'Bluetooth',
            ConnectivityResult.vpn => 'VPN',
            ConnectivityResult.satellite => 'Satellite',
            ConnectivityResult.other => 'Other',
            ConnectivityResult.none => 'No connection',
          };
        })
        .join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Wi-Fi Talkie'),
        actions: [
          IconButton(
            onPressed: _editDisplayName,
            tooltip: 'Set network name',
            icon: const Icon(Icons.badge_outlined),
          ),
          IconButton(
            onPressed: _isLoading ? null : _loadDetails,
            tooltip: 'Refresh network details',
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadDetails,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(
              'Android device connection',
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Current network information reported by the device.',
              style: theme.textTheme.bodyLarge,
            ),
            const SizedBox(height: 24),
            if (_isLoading)
              const Center(
                child: Padding(
                  padding: EdgeInsets.all(32),
                  child: CircularProgressIndicator(),
                ),
              )
            else if (_error != null)
              _ErrorMessage(error: _error!, onRetry: _loadDetails)
            else if (_details != null) ...[
              _DetailsList(details: _details!),
              if (_details!.isWifi) ...[
                const SizedBox(height: 24),
                _NetworkDevicesSection(
                  devices: _devices,
                  isScanning: _isScanning,
                  error: _scanError,
                  scope: _scanScope,
                  selectedDeviceIps: _selectedDeviceIps,
                  onToggleDevice: (device) {
                    setState(() {
                      if (_selectedDeviceIps.contains(device.ipAddress)) {
                        _selectedDeviceIps.remove(device.ipAddress);
                      } else if (device.usesThisApp) {
                        _selectedDeviceIps.add(device.ipAddress);
                      }
                    });
                  },
                  onSendMessage: _sendMessage,
                  onScan: _scanNetwork,
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class NetworkDetails {
  const NetworkDetails({
    required this.connection,
    required this.wifiIp,
    required this.wifiIpv6,
    required this.subnetMask,
    required this.broadcast,
    required this.gateway,
  });

  final String connection;
  final String? wifiIp;
  final String? wifiIpv6;
  final String? subnetMask;
  final String? broadcast;
  final String? gateway;

  bool get isWifi => connection.contains('Wi-Fi');
}

class NetworkDevice {
  const NetworkDevice({
    required this.ipAddress,
    required this.port,
    this.appDeviceName,
  });

  final String ipAddress;
  final int port;
  final String? appDeviceName;

  bool get usesThisApp => appDeviceName != null;

  NetworkDevice copyWith({String? appDeviceName}) => NetworkDevice(
    ipAddress: ipAddress,
    port: port,
    appDeviceName: appDeviceName,
  );
}

class DiscoveredDevice {
  const DiscoveredDevice({required this.ipAddress, required this.deviceName});

  final String ipAddress;
  final String deviceName;
}

class NetworkScanResult {
  const NetworkScanResult({required this.devices, required this.scope});

  final List<NetworkDevice> devices;
  final String scope;
}

class SameAppScanResult {
  const SameAppScanResult({required this.devices, required this.scope});

  final List<DiscoveredDevice> devices;
  final String scope;
}

class NetworkScanner {
  static const _commonPorts = [80, 443, 8080, 22, 445, 62078];
  static const _batchSize = 32;
  static const _timeout = Duration(milliseconds: 350);

  Future<NetworkScanResult> scan({
    required String ipAddress,
    required String subnetMask,
  }) async {
    final ip = _parseIpv4(ipAddress);
    final mask = _parseIpv4(subnetMask);
    final scanMask = ((~_toInt(mask)) & 0xffffffff) > 254
        ? [255, 255, 255, 0]
        : mask;
    final network = [
      ip[0] & scanMask[0],
      ip[1] & scanMask[1],
      ip[2] & scanMask[2],
      ip[3] & scanMask[3],
    ];
    final hostCount = (~_toInt(scanMask)) & 0xffffffff;
    final addresses = <String>[];
    for (var host = 1; host < hostCount; host++) {
      final candidate = _fromInt(_toInt(network) | host);
      if (candidate != ipAddress) addresses.add(candidate);
    }

    final devices = <NetworkDevice>[];
    for (var index = 0; index < addresses.length; index += _batchSize) {
      final results = await Future.wait(
        addresses.skip(index).take(_batchSize).map(_probe),
      );
      devices.addAll(results.whereType<NetworkDevice>());
    }
    return NetworkScanResult(
      devices: devices,
      scope: '${_fromInt(_toInt(network))}/${_prefixLength(scanMask)}',
    );
  }

  Future<NetworkDevice?> _probe(String ipAddress) async {
    for (final port in _commonPorts) {
      try {
        final socket = await Socket.connect(ipAddress, port, timeout: _timeout);
        socket.destroy();
        return NetworkDevice(ipAddress: ipAddress, port: port);
      } on SocketException {
        // Try the next common service port.
      } on TimeoutException {
        // Try the next common service port.
      }
    }
    return null;
  }

  List<int> _parseIpv4(String value) {
    final parts = value.split('.').map(int.parse).toList();
    if (parts.length != 4 || parts.any((part) => part < 0 || part > 255)) {
      throw FormatException('Invalid IPv4 address: $value');
    }
    return parts;
  }

  int _toInt(List<int> parts) =>
      (parts[0] << 24) | (parts[1] << 16) | (parts[2] << 8) | parts[3];

  int _prefixLength(List<int> mask) => mask.fold(0, (total, part) {
    var bits = part;
    var count = 0;
    while (bits != 0) {
      count += bits & 1;
      bits >>= 1;
    }
    return total + count;
  });

  String _fromInt(int value) => [
    (value >> 24) & 255,
    (value >> 16) & 255,
    (value >> 8) & 255,
    value & 255,
  ].join('.');
}

class SameAppDiscovery {
  static const _appId = 'test_application_1';
  static const port = 45454;
  static const _scanDuration = Duration(seconds: 2);

  RawDatagramSocket? _socket;
  String? _localIp;
  String _deviceName = 'Android device';
  final Map<String, DiscoveredDevice> _devices = {};
  void Function(String senderName, String message)? onMessage;

  Future<void> start({
    required String localIp,
    required String deviceName,
  }) async {
    if (_socket != null && _localIp == localIp) {
      _deviceName = deviceName;
      _sendAnnouncement(InternetAddress(_broadcastFor(localIp)));
      return;
    }
    stop();
    _localIp = localIp;
    _deviceName = deviceName;
    _socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      port,
      reuseAddress: true,
      reusePort: true,
    );
    _socket!.broadcastEnabled = true;
    _socket!.listen(_handleEvent);
    _sendAnnouncement(InternetAddress(_broadcastFor(localIp)));
  }

  Future<SameAppScanResult> discover({
    required String localIp,
    required String deviceName,
    String? broadcastAddress,
    String? subnetMask,
  }) async {
    await start(localIp: localIp, deviceName: deviceName);
    _devices.clear();
    final target = broadcastAddress ?? _broadcastFor(localIp, subnetMask);
    _send({
      'appId': _appId,
      'type': 'discover',
      'deviceName': deviceName,
    }, InternetAddress(target));
    await Future<void>.delayed(_scanDuration);
    return SameAppScanResult(
      devices: _devices.values.toList(),
      scope: 'broadcast $target',
    );
  }

  void dispose() => stop();

  void sendMessage(Iterable<String> recipientIps, String message) {
    for (final recipientIp in recipientIps) {
      _send({
        'appId': _appId,
        'type': 'message',
        'deviceName': _deviceName,
        'message': message,
      }, InternetAddress(recipientIp));
    }
  }

  void stop() {
    _socket?.close();
    _socket = null;
    _localIp = null;
  }

  void _handleEvent(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final datagram = _socket?.receive();
    if (datagram == null) return;
    try {
      final message = jsonDecode(utf8.decode(datagram.data));
      if (message is! Map || message['appId'] != _appId) return;
      final senderIp = datagram.address.address;
      if (senderIp == _localIp) return;
      final device = DiscoveredDevice(
        ipAddress: senderIp,
        deviceName: message['deviceName'] as String? ?? 'Unnamed device',
      );
      _devices[senderIp] = device;
      if (message['type'] == 'message' && message['message'] is String) {
        onMessage?.call(device.deviceName, message['message'] as String);
      }
      if (message['type'] == 'discover') {
        _sendAnnouncement(datagram.address);
      }
    } on FormatException {
      // Ignore datagrams that are not valid discovery messages.
    } on TypeError {
      // Ignore discovery messages with an invalid shape.
    }
  }

  void _sendAnnouncement(InternetAddress address) {
    _send({
      'appId': _appId,
      'type': 'announce',
      'deviceName': _deviceName,
    }, address);
  }

  void _send(Map<String, Object?> message, InternetAddress address) {
    final socket = _socket;
    if (socket == null) return;
    socket.send(utf8.encode(jsonEncode(message)), address, port);
  }

  String _broadcastFor(String ipAddress, [String? subnetMask]) {
    final ip = _parseIpv4(ipAddress);
    final mask = _parseIpv4(subnetMask ?? '255.255.255.0');
    return List.generate(
      4,
      (index) => (ip[index] | (~mask[index] & 255)),
    ).join('.');
  }

  List<int> _parseIpv4(String value) {
    final parts = value.split('.').map(int.parse).toList();
    if (parts.length != 4 || parts.any((part) => part < 0 || part > 255)) {
      throw FormatException('Invalid IPv4 address: $value');
    }
    return parts;
  }
}

class _DetailsList extends StatelessWidget {
  const _DetailsList({required this.details});

  final NetworkDetails details;

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        initiallyExpanded: false,
        leading: const Icon(Icons.network_check),
        title: const Text('Connection details'),
        subtitle: Text(details.connection),
        children: [
          _DetailRow(
            icon: Icons.network_check,
            label: 'Connection',
            value: details.connection,
          ),
          _DetailRow(
            icon: Icons.lan,
            label: 'IPv4 address',
            value: details.wifiIp,
          ),
          _DetailRow(
            icon: Icons.language,
            label: 'IPv6 address',
            value: details.wifiIpv6,
          ),
          _DetailRow(
            icon: Icons.account_tree,
            label: 'Subnet mask',
            value: details.subnetMask,
          ),
          _DetailRow(
            icon: Icons.campaign,
            label: 'Broadcast',
            value: details.broadcast,
          ),
          _DetailRow(
            icon: Icons.router,
            label: 'Gateway',
            value: details.gateway,
            showDivider: false,
          ),
        ],
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.icon,
    required this.label,
    required this.value,
    this.showDivider = true,
  });

  final IconData icon;
  final String label;
  final String? value;
  final bool showDivider;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        ListTile(
          leading: Icon(icon),
          title: Text(label),
          subtitle: Text(value ?? 'Unavailable'),
        ),
        if (showDivider) const Divider(height: 1, indent: 72),
      ],
    );
  }
}

class _NetworkDevicesSection extends StatelessWidget {
  const _NetworkDevicesSection({
    required this.devices,
    required this.isScanning,
    required this.error,
    required this.scope,
    required this.selectedDeviceIps,
    required this.onToggleDevice,
    required this.onSendMessage,
    required this.onScan,
  });

  final List<NetworkDevice> devices;
  final bool isScanning;
  final Object? error;
  final String? scope;
  final Set<String> selectedDeviceIps;
  final ValueChanged<NetworkDevice> onToggleDevice;
  final VoidCallback onSendMessage;
  final VoidCallback onScan;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Devices on this Wi-Fi network',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        Text(
          scope == null
              ? 'Finds reachable devices on the same Wi-Fi and identifies this app.'
              : 'Checked $scope for reachable devices and this app\'s peers.',
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: isScanning ? null : onScan,
          icon: isScanning
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.radar),
          label: Text(isScanning ? 'Scanning...' : 'Scan network'),
        ),
        if (devices.any((device) => device.usesThisApp)) ...[
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: selectedDeviceIps.isEmpty ? null : onSendMessage,
            icon: const Icon(Icons.send),
            label: Text('Send message (${selectedDeviceIps.length})'),
          ),
        ],
        if (error != null) ...[
          const SizedBox(height: 12),
          Text('Could not scan this network: $error'),
        ] else if (!isScanning && devices.isNotEmpty) ...[
          const SizedBox(height: 12),
          Card(
            child: Column(
              children: [
                for (var index = 0; index < devices.length; index++)
                  ListTile(
                    onTap: devices[index].usesThisApp
                        ? () => onToggleDevice(devices[index])
                        : null,
                    leading: Icon(
                      devices[index].usesThisApp
                          ? Icons.verified_user
                          : Icons.devices,
                      color: devices[index].usesThisApp ? Colors.teal : null,
                    ),
                    title: Text(
                      devices[index].appDeviceName ?? devices[index].ipAddress,
                    ),
                    subtitle: Text(
                      devices[index].usesThisApp
                          ? '${devices[index].ipAddress} - This app is active'
                          : '${devices[index].ipAddress} - Reachable device',
                    ),
                    tileColor: devices[index].usesThisApp
                        ? Colors.teal.withValues(alpha: 0.08)
                        : null,
                    trailing: devices[index].usesThisApp
                        ? Checkbox(
                            value: selectedDeviceIps.contains(
                              devices[index].ipAddress,
                            ),
                            onChanged: (_) => onToggleDevice(devices[index]),
                          )
                        : const Tooltip(
                            message: 'This device is not running this app',
                            child: Icon(Icons.block_outlined),
                          ),
                    dense: true,
                    shape: index == devices.length - 1
                        ? null
                        : const Border(
                            bottom: BorderSide(color: Colors.black12),
                          ),
                  ),
              ],
            ),
          ),
        ] else if (!isScanning) ...[
          const SizedBox(height: 12),
          const Text('No reachable devices found yet.'),
        ],
      ],
    );
  }
}

class _MessageDialog extends StatefulWidget {
  const _MessageDialog({required this.recipientCount});

  final int recipientCount;

  @override
  State<_MessageDialog> createState() => _MessageDialogState();
}

class _MessageDialogState extends State<_MessageDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _send() {
    final message = _controller.text.trim();
    if (message.isNotEmpty) Navigator.of(context).pop(message);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Message ${widget.recipientCount} device(s)'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: 500,
        maxLines: 5,
        decoration: const InputDecoration(
          hintText: 'Type a message',
          border: OutlineInputBorder(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: _send,
          icon: const Icon(Icons.send),
          label: const Text('Send'),
        ),
      ],
    );
  }
}

class _DisplayNameDialog extends StatefulWidget {
  const _DisplayNameDialog({required this.initialName});

  final String initialName;

  @override
  State<_DisplayNameDialog> createState() => _DisplayNameDialogState();
}

class _DisplayNameDialogState extends State<_DisplayNameDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialName);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    Navigator.of(context).pop(_controller.text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Name this device'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: 40,
        decoration: const InputDecoration(labelText: 'Network name'),
        onSubmitted: (_) => _save(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}

class _ErrorMessage extends StatelessWidget {
  const _ErrorMessage({required this.error, required this.onRetry});

  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        const Icon(Icons.error_outline, size: 48),
        const SizedBox(height: 12),
        const Text('Could not read network details.'),
        const SizedBox(height: 4),
        Text(error.toString(), textAlign: TextAlign.center),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: onRetry,
          icon: const Icon(Icons.refresh),
          label: const Text('Try again'),
        ),
      ],
    );
  }
}
