/// The two kinds of LoRa radio firmware UpChat talks to.
enum RadioFamily {
  meshtastic('Meshtastic'),
  meshcore('MeshCore');

  const RadioFamily(this.label);
  final String label;
}

/// Bluetooth service of MeshCore companion radios (Nordic UART service).
const meshCoreBleService = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';

/// MeshCore companions name themselves `MeshCore-` + node name over Bluetooth.
final meshCoreBleName = RegExp(r'^MeshCore[-_ ]', caseSensitive: false);
