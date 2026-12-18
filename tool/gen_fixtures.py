"""Generates protocol fixtures with the official protobuf bindings.

Run: pip install meshtastic && python3 tool/gen_fixtures.py > test/fixtures/proto_fixtures.json
The Dart codec tests decode these bytes and must re-encode them identically.
"""
import json
from meshtastic.protobuf import mesh_pb2, channel_pb2, config_pb2, admin_pb2, telemetry_pb2, apponly_pb2, portnums_pb2, module_config_pb2

fx = {}

def add(name, msg):
    fx[name] = msg.SerializeToString().hex()

data = mesh_pb2.Data(portnum=portnums_pb2.TEXT_MESSAGE_APP, payload="Salut 👋 l'équipe".encode(), reply_id=0xDEADBEEF)
pkt = mesh_pb2.MeshPacket(**{'from': 0x33445501}, to=0xFFFFFFFF, channel=1, decoded=data, id=0x9DE36DFA,
                          rx_time=1765970000, rx_snr=-7.25, hop_limit=2, want_ack=True, priority=70,
                          rx_rssi=-112, hop_start=3)
add('packet_text', pkt)
add('to_radio_packet', mesh_pb2.ToRadio(packet=pkt))
add('to_radio_want_config', mesh_pb2.ToRadio(want_config_id=123456789))
add('to_radio_heartbeat', mesh_pb2.ToRadio(heartbeat=mesh_pb2.Heartbeat()))

user = mesh_pb2.User(id='!3d82140c', long_name='Base Yaoundé', short_name='BY1', hw_model=mesh_pb2.RAK4631, role=0, public_key=bytes(range(32)))
add('user', user)
pos = mesh_pb2.Position(latitude_i=38483000, longitude_i=115020000, altitude=726, time=1765970000, ground_speed=0, sats_in_view=9, precision_bits=32)
add('position', pos)
neg = mesh_pb2.Position(latitude_i=-339000000, longitude_i=-701000000, altitude=-12, time=1)
add('position_negative', neg)
ni = mesh_pb2.NodeInfo(num=0x3D82140C, user=user, position=pos, snr=6.5, last_heard=1765970001,
                       device_metrics=telemetry_pb2.DeviceMetrics(battery_level=87, voltage=4.01, channel_utilization=3.5, air_util_tx=0.75, uptime_seconds=3600),
                       hops_away=0, is_favorite=True)
add('from_radio_node_info', mesh_pb2.FromRadio(id=7, node_info=ni))
add('from_radio_my_info', mesh_pb2.FromRadio(id=1, my_info=mesh_pb2.MyNodeInfo(my_node_num=0x3D82140C, reboot_count=4, min_app_version=30200, pio_env='native', nodedb_count=12)))
add('from_radio_config_complete', mesh_pb2.FromRadio(id=99, config_complete_id=123456789))
ch = channel_pb2.Channel(index=1, role=channel_pb2.Channel.SECONDARY,
                         settings=channel_pb2.ChannelSettings(psk=bytes(range(1, 33)), name='Famille', id=0x01020304,
                                                              module_settings=channel_pb2.ModuleSettings(position_precision=13)))
add('from_radio_channel', mesh_pb2.FromRadio(id=8, channel=ch))
lora = config_pb2.Config.LoRaConfig(use_preset=True, modem_preset=config_pb2.Config.LoRaConfig.LONG_FAST,
                                    region=config_pb2.Config.LoRaConfig.EU_868, hop_limit=3, tx_enabled=True, tx_power=27,
                                    sx126x_rx_boosted_gain=True, ignore_incoming=[1, 2])
add('lora_config', lora)
add('from_radio_config_lora', mesh_pb2.FromRadio(id=9, config=config_pb2.Config(lora=lora)))
add('from_radio_queue_status', mesh_pb2.FromRadio(id=10, queueStatus=mesh_pb2.QueueStatus(res=0, free=15, maxlen=16, mesh_packet_id=0x9DE36DFA)))
add('routing_ack', mesh_pb2.Routing(error_reason=mesh_pb2.Routing.NONE))
add('routing_nak', mesh_pb2.Routing(error_reason=mesh_pb2.Routing.MAX_RETRANSMIT))
add('route_discovery', mesh_pb2.RouteDiscovery(route=[0x11111111, 0x22222222], snr_towards=[24, -8, 12], route_back=[0x33333333], snr_back=[-4]))
add('telemetry_device', telemetry_pb2.Telemetry(time=1765970000, device_metrics=telemetry_pb2.DeviceMetrics(battery_level=101, voltage=4.2)))
add('telemetry_env', telemetry_pb2.Telemetry(time=1765970000, environment_metrics=telemetry_pb2.EnvironmentMetrics(temperature=21.5, relative_humidity=48.0, barometric_pressure=1013.25)))
cs = apponly_pb2.ChannelSet(settings=[channel_pb2.ChannelSettings(psk=b'\x01', name=''), channel_pb2.ChannelSettings(psk=bytes(16), name='Equipe')],
                            lora_config=config_pb2.Config.LoRaConfig(use_preset=True, region=config_pb2.Config.LoRaConfig.EU_868, hop_limit=3, tx_enabled=True))
add('channel_set', cs)
add('admin_set_owner', admin_pb2.AdminMessage(set_owner=mesh_pb2.User(id='!3d82140c', long_name='Alpha', short_name='ALF')))
add('admin_get_channel_2', admin_pb2.AdminMessage(get_channel_request=3))
add('admin_get_config_lora', admin_pb2.AdminMessage(get_config_request=admin_pb2.AdminMessage.LORA_CONFIG))
add('admin_begin_edit', admin_pb2.AdminMessage(begin_edit_settings=True))
add('admin_commit_edit', admin_pb2.AdminMessage(commit_edit_settings=True))
add('admin_set_channel', admin_pb2.AdminMessage(set_channel=ch))
wp = mesh_pb2.Waypoint(id=0x1A2B3C4D, latitude_i=38483000, longitude_i=-115020000, expire=1766000000, locked_to=0x3D82140C,
                       name='Refuge', description='Point d\'eau à 200 m', icon=0x1F3D5)
add('waypoint', wp)
add('waypoint_delete', mesh_pb2.Waypoint(id=0x1A2B3C4D, expire=1))
add('admin_set_fixed_position', admin_pb2.AdminMessage(set_fixed_position=mesh_pb2.Position(latitude_i=38483000, longitude_i=115020000, time=1765970000)))
add('admin_set_config_lora', admin_pb2.AdminMessage(set_config=config_pb2.Config(lora=lora)))
# Module configs and the settings editor (block 1c).
M = module_config_pb2.ModuleConfig
add('admin_get_module_mqtt', admin_pb2.AdminMessage(get_module_config_request=admin_pb2.AdminMessage.MQTT_CONFIG))
add('admin_get_module_neighbor', admin_pb2.AdminMessage(get_module_config_request=admin_pb2.AdminMessage.NEIGHBORINFO_CONFIG))
telemetry = M.TelemetryConfig(device_update_interval=900, environment_measurement_enabled=True, environment_display_fahrenheit=False, power_screen_enabled=True)
add('module_telemetry', M(telemetry=telemetry))
add('admin_set_module_telemetry', admin_pb2.AdminMessage(set_module_config=M(telemetry=telemetry)))
add('admin_response_module_neighbor', admin_pb2.AdminMessage(get_module_config_response=M(neighbor_info=M.NeighborInfoConfig(enabled=True, update_interval=14400, transmit_over_lora=True))))
add('fromradio_module_mqtt', mesh_pb2.FromRadio(id=7, moduleConfig=M(mqtt=M.MQTTConfig(enabled=True, address='mqtt.example.org', username='u', encryption_enabled=True, map_reporting_enabled=True, map_report_settings=M.MapReportSettings(publish_interval_secs=3600, position_precision=13)))))
pos = config_pb2.Config.PositionConfig(position_broadcast_secs=900, gps_mode=config_pb2.Config.PositionConfig.ENABLED, position_flags=811, rx_gpio=0, broadcast_smart_minimum_distance=100)
add('config_position', config_pb2.Config(position=pos))
pos_edited = config_pb2.Config.PositionConfig(); pos_edited.CopyFrom(pos)
pos_edited.position_broadcast_secs = 1800; pos_edited.gps_mode = config_pb2.Config.PositionConfig.DISABLED; pos_edited.fixed_position = True
add('config_position_edited', config_pb2.Config(position=pos_edited))
add('config_lora_negative_power', config_pb2.Config(lora=config_pb2.Config.LoRaConfig(use_preset=True, region=3, tx_power=-3, frequency_offset=-1.5, hop_limit=3, tx_enabled=True)))
print(json.dumps(fx, indent=1, sort_keys=True))
