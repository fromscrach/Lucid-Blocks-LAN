extends Node

const PORT := 27631
const DISCOVERY_PORT := 27632
const DISCOVERY_TAG := "lucid-lan-discovery-v1"
const DISCOVERY_MULTICAST := "239.255.107.31"
const DISCOVERY_INTERVAL := 1.25
const DISCOVERY_EXPIRY_MS := 4500
const PROTOCOL := 9
const LEYLINE_SCENE := "res://main/world/living_block/cutscene_block/cutscene_block.tscn"
const LEYLINE_BLOCK_ID := 32
const CHALLENGE_DIMENSION := 4
const LEYLINE_REQUEST_REACH := 6.5
const MAX_EDITS := 8192
const CHUNK_VOXELS := 16 * 16 * 16
const CHUNK_BLOCK_BYTES := CHUNK_VOXELS * 4
const CHUNK_WATER_AWAKE_BYTES := CHUNK_VOXELS / 64
const CHUNK_SNAPSHOT_BYTES := CHUNK_BLOCK_BYTES + CHUNK_VOXELS * 2 + CHUNK_WATER_AWAKE_BYTES
const CHUNKS_PER_TICK := 8
const AIR_BLOCK_ID := 0
const GUEST_EDITS_PER_SECOND := 128
const SEND_INTERVAL := 1.0 / 15.0
const MELEE_REACH := 4.8
const MELEE_DAMAGE := 2
const MELEE_COOLDOWN_MS := 400
const MELEE_HIT_RADIUS := 0.58
const MELEE_BODY_OFFSET := Vector3(0, 0.8, 0)
const INVENTORY_SAVE_INTERVAL := 5.0
const INVENTORY_DIR := "user://lucid_lan_inventories"
const INVENTORY_NODES := ["Inventory", "Hotbar", "Equipment", "FusionSource", "FusionResult"]
const STARTER_ITEMS := [
	"res://main/items/data/ropes/forever_hookshot.tres",
	"res://main/items/data/tools/sword.tres",
	"res://main/items/data/spawners/bubblebear_spawner.tres",
]
const REGISTER_KEYS := [
	"world_seed", "dimension", "divine", "wrath", "upside_down",
	"in_challenge", "in_ending", "in_torus", "challenge_attempts_remaining",
]
const CREATURE_MODELS := [
	"res://main/entity/bubblebear/model/bubblebear.glb",
	"res://main/entity/bunnicorn/model/bunnicorn.glb",
	"res://main/entity/chicken/model/chicken.glb",
	"res://main/entity/manikin/model/manikin.glb",
	"res://main/entity/sheep/model/sheep.glb",
	"res://main/entity/wildebeest/model/wildebeest.glb",
]

var main: Node
var player: CharacterBody3D
var world: Node
var save_manager: Node
var peer: ENetMultiplayerPeer
var hosting := false
var auto_host_suppressed := false
var playable := false
var loading := false
var follow_world := false
var epoch := 0
var loaded_epoch := 0
var host_position := Vector3.ZERO
var world_config: Dictionary = {}
var avatars: Dictionary = {}
var avatar_targets: Dictionary = {}
var creature_choices: Dictionary = {}
var positions: Dictionary = {}
var angles: Dictionary = {}
var guest_edit_limits: Dictionary = {}
var last_swing_time: Dictionary = {}
var block_types: Dictionary = {}
var edits: Dictionary = {}
var pending_edits: Dictionary = {}
var host_edits_by_dimension: Dictionary = {}
var terrain_transfers: Dictionary = {}
var guest_saved_chunks: Dictionary = {}
var guest_world_edits: Dictionary = {}
var guest_terrain_ready := false
var applying_edit := false
var guest_inventory_key := ""
var guest_inventory_live := false
var guest_inventory_cache_key := ""
var guest_inventory_cache: Dictionary = {}
var inventory_save_pending := false
var inventory_save_timer := 0.0
var leaving_guest_world := false
var original_quit_label := ""
var host_arrow: Node2D
var leyline_notice: Label
var leyline_notice_time := 0.0
var send_timer := 0.0
var connect_deadline := 0
var host_suspended := false
var restore_mouse_capture := false
var panel: ColorRect
var address: LineEdit
var local_ip_label: Label
var discovered_hosts_label: Label
var discovered_hosts_list: VBoxContainer
var discovery_host: PacketPeerUDP
var discovery_client: PacketPeerUDP
var discovery_nonce := ""
var discovery_timer := 0.0
var discovery_started_ms := 0
var discovered_hosts: Dictionary = {}
var status: Label
var host_button: Button
var join_button: Button
var disconnect_button: Button
var back_button: Button
var menu_entry: Button
var suspended_menu: Control


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_physics_priority = 100
	_attach.call_deferred()


func _attach() -> void:
	main = get_tree().root.get_node_or_null("Main")
	if main == null:
		return
	player = main.get_node("Player")
	world = main.get_node("World")
	save_manager = main.get_node("%SaveFileManager")
	main.game_playable.connect(_world_playable)
	main.game_quit.connect(_world_quit)
	world.block_placed.connect(_block_placed)
	world.block_broken.connect(_block_broken)
	world.chunk_loaded.connect(func(coordinate: Vector3i) -> void: _restore_saved_leylines.call_deferred(coordinate, epoch))
	get_tree().node_added.connect(_on_leyline_node_added)
	multiplayer.peer_disconnected.connect(_peer_disconnected)
	multiplayer.connected_to_server.connect(_connected)
	multiplayer.connection_failed.connect(_connection_failed)
	multiplayer.server_disconnected.connect(_server_disconnected)
	_build_panel()
	_build_host_arrow()
	_build_leyline_notice()
	var save_list := main.get_node_or_null("UI/SaveFileMenu/%SaveFileVBoxContainer")
	if save_list != null:
		save_list.child_entered_tree.connect(func(entry: Node) -> void: _filter_guest_save_entry.call_deferred(entry))
	_add_menu_entry("UI/MainMenu")
	_add_menu_entry("UI/GameMenu")
	print("Lucid LAN loaded. Open LAN Multiplayer from the title or pause menu.")


func _add_menu_entry(path: NodePath) -> void:
	var menu := main.get_node_or_null(path)
	if menu == null:
		return
	var settings: Button = menu.get_node_or_null("%SettingsButton")
	if settings == null:
		push_warning("Lucid LAN could not find the settings button under %s." % path)
		return
	var entry := Button.new()
	entry.name = "LanMultiplayerButton"
	entry.text = "LAN Multiplayer"
	var buttons := settings.get_parent()
	buttons.add_child(entry)
	buttons.move_child(entry, settings.get_index() + 1)
	entry.pressed.connect(_open_panel.bind(entry))


func _build_panel() -> void:
	panel = ColorRect.new()
	panel.name = "LanMultiplayerOverlay"
	panel.color = Color(0, 0, 0, 0.65)
	# The title menu's background draws at z-index 1 in the same canvas.
	panel.z_index = 10
	panel.process_mode = Node.PROCESS_MODE_ALWAYS
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	panel.theme = Theme.new()
	panel.theme.default_font_size = 8
	panel.visible = false
	main.get_node("UI").add_child(panel)
	panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var center_panel := CenterContainer.new()
	panel.add_child(center_panel)
	center_panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var card := PanelContainer.new()
	card.custom_minimum_size = Vector2(280, 208)
	center_panel.add_child(card)
	var margin := MarginContainer.new()
	for side in ["left", "top", "right", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 10)
	card.add_child(margin)
	var controls := VBoxContainer.new()
	margin.add_child(controls)
	var heading := Label.new()
	heading.text = "LAN Multiplayer"
	heading.add_theme_font_size_override("font_size", 9)
	controls.add_child(heading)
	address = LineEdit.new()
	address.placeholder_text = "Host IPv4 address or hostname"
	address.text = "127.0.0.1"
	controls.add_child(address)
	var buttons := HBoxContainer.new()
	controls.add_child(buttons)
	host_button = _add_button(buttons, "Host", _host)
	join_button = _add_button(buttons, "Join", _join)
	disconnect_button = _add_button(buttons, "Disconnect", _disconnect)
	back_button = _add_button(buttons, "Back", _close_panel)
	status = Label.new()
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	controls.add_child(status)
	var ip_list := ScrollContainer.new()
	ip_list.name = "LanAddresses"
	ip_list.custom_minimum_size.y = 48
	ip_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	ip_list.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	controls.add_child(ip_list)
	var network_info := VBoxContainer.new()
	network_info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ip_list.add_child(network_info)
	local_ip_label = Label.new()
	local_ip_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	local_ip_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	network_info.add_child(local_ip_label)
	discovered_hosts_label = Label.new()
	discovered_hosts_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	network_info.add_child(discovered_hosts_label)
	discovered_hosts_list = VBoxContainer.new()
	network_info.add_child(discovered_hosts_list)
	_status("Load a world to host, or join from the title screen. UDP %d." % PORT)


func _add_button(row: HBoxContainer, title: String, action: Callable) -> Button:
	var button := Button.new()
	button.text = title
	button.pressed.connect(action)
	row.add_child(button)
	return button


func _open_panel(entry: Button = null) -> void:
	if panel.visible:
		return
	menu_entry = entry
	_update_menu_controls()
	_refresh_local_ips()
	var source_path := "UI/GameMenu" if playable else "UI/MainMenu"
	var source_menu: Control = main.get_node_or_null(source_path)
	if source_menu != null and source_menu.get("active") == true:
		suspended_menu = source_menu
		suspended_menu.deactivate()
	var mouse_handler := get_tree().root.get_node_or_null("MouseHandler")
	restore_mouse_capture = mouse_handler != null and mouse_handler.captured
	if mouse_handler != null:
		mouse_handler.release()
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	panel.show()
	if address.visible:
		address.grab_focus()
	else:
		back_button.grab_focus()


func _update_menu_controls() -> void:
	var can_join: bool = not playable and not world.load_enabled and peer == null
	address.visible = can_join
	join_button.visible = can_join
	host_button.visible = playable and peer == null
	disconnect_button.visible = peer != null
	discovered_hosts_label.visible = can_join
	discovered_hosts_list.visible = can_join


func _refresh_local_ips() -> void:
	var addresses := PackedStringArray()
	for ip in IP.get_local_addresses():
		if _is_lan_ipv4(ip):
			addresses.append(ip)
	if addresses.is_empty():
		local_ip_label.text = "This computer has no LAN IPv4 address"
	else:
		var heading := "Your LAN IP" if addresses.size() == 1 else "Your LAN IPs"
		local_ip_label.text = "%s\n%s" % [heading, "\n".join(addresses)]


func _input(event: InputEvent) -> void:
	if panel == null or not main.get("loaded"):
		return
	if panel.visible and (event.is_action_pressed("ui_cancel") or event.is_action_pressed("back") or event.is_action_pressed("pause")):
		get_viewport().set_input_as_handled()
		_close_panel()
		return
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F8:
		get_viewport().set_input_as_handled()
		if panel.visible:
			_close_panel()
		else:
			_open_panel()


func _close_panel() -> void:
	panel.hide()
	_stop_discovery_scan()
	if is_instance_valid(suspended_menu) and suspended_menu.is_visible_in_tree():
		suspended_menu.activate()
	suspended_menu = null
	if is_instance_valid(menu_entry) and menu_entry.is_visible_in_tree():
		menu_entry.grab_focus()
	menu_entry = null
	if restore_mouse_capture and playable and not get_tree().paused:
		var mouse_handler := get_tree().root.get_node_or_null("MouseHandler")
		if mouse_handler != null:
			mouse_handler.capture()
		player.consume_actions()
	restore_mouse_capture = false


func _status(message: String) -> void:
	if status != null:
		status.text = message
		_update_menu_controls()
	print("Lucid LAN: ", message)


func _host() -> void:
	if peer != null or not playable:
		_status("Load a world and disconnect any existing session before hosting.")
		return
	var server := ENetMultiplayerPeer.new()
	var error := server.create_server(PORT, 7)
	if error != OK:
		_status("Could not open UDP %d (%s)." % [PORT, error_string(error)])
		return
	peer = server
	hosting = true
	creature_choices[1] = randi_range(0, CREATURE_MODELS.size() - 1)
	multiplayer.multiplayer_peer = peer
	_start_discovery_host()
	_publish_world()
	_refresh_local_ips()
	_status("Hosting on UDP %d." % PORT if discovery_host != null else "Hosting on UDP %d. Discovery unavailable. Guests can join by IP." % PORT)


func _join() -> void:
	if peer != null or playable or world.load_enabled or loading or follow_world:
		_status("Return to the title screen and disconnect before joining.")
		return
	var hostname := address.text.strip_edges()
	if hostname.is_empty():
		_status("Enter the host's LAN address.")
		return
	var client := ENetMultiplayerPeer.new()
	var error := client.create_client(hostname, PORT)
	if error != OK:
		_status("Could not connect (%s)." % error_string(error))
		return
	peer = client
	multiplayer.multiplayer_peer = peer
	_stop_discovery_scan()
	connect_deadline = Time.get_ticks_msec() + 10000
	_status("Connecting to %s…" % hostname)


func _connected() -> void:
	_status("Connected. Waiting for the host's world…")
	_hello.rpc_id(1, PROTOCOL, str(ProjectSettings.get_setting("application/config/version")))


func _connection_failed() -> void:
	_end_session("Connection failed.")


func _server_disconnected() -> void:
	_end_session("The host disconnected.")


func _disconnect() -> void:
	_end_session("Disconnected.")


func _end_session(message: String) -> void:
	_save_guest_inventory()
	guest_inventory_live = false
	guest_inventory_key = ""
	if peer != null and (playable or loading or follow_world):
		auto_host_suppressed = true
	_clear_presence()
	if discovery_host != null:
		discovery_host.close()
		discovery_host = null
	if host_suspended and playable and not loading:
		player.disabled = false
	host_suspended = false
	if peer != null:
		peer.close()
		multiplayer.multiplayer_peer = null
	peer = null
	hosting = false
	follow_world = false
	epoch = 0
	loaded_epoch = 0
	connect_deadline = 0
	edits = {}
	pending_edits = {}
	host_edits_by_dimension.clear()
	terrain_transfers.clear()
	guest_saved_chunks.clear()
	guest_world_edits.clear()
	guest_terrain_ready = false
	_status(message)


func _start_discovery_host() -> void:
	var socket := PacketPeerUDP.new()
	if socket.bind(DISCOVERY_PORT, "0.0.0.0") == OK:
		discovery_host = socket
		for adapter in IP.get_local_interfaces():
			for ip in adapter.addresses:
				if _is_lan_ipv4(ip):
					socket.join_multicast_group(DISCOVERY_MULTICAST, adapter.name)
					break


func _is_lan_ipv4(ip: String) -> bool:
	return ip.is_valid_ip_address() and ":" not in ip and not ip.begins_with("127.")


func _discovery_targets() -> PackedStringArray:
	var targets := PackedStringArray(["255.255.255.255", DISCOVERY_MULTICAST, "127.0.0.1"])
	# Limited broadcast can follow the wrong adapter. Also probe each local /24
	# broadcast address, which covers common home LANs and routes by subnet.
	for ip in IP.get_local_addresses():
		if _is_lan_ipv4(ip):
			var broadcast := ip.get_slice(".", 0) + "." + ip.get_slice(".", 1) + "." + ip.get_slice(".", 2) + ".255"
			if broadcast not in targets:
				targets.append(broadcast)
	return targets


func _stop_discovery_scan() -> void:
	if discovery_client != null:
		discovery_client.close()
		discovery_client = null
	for entry in discovered_hosts.values():
		entry.button.queue_free()
	discovered_hosts.clear()


func _poll_discovery(delta: float) -> void:
	if discovery_host != null:
		_respond_to_discovery()
	if panel == null or not panel.visible or not join_button.visible:
		if discovery_client != null:
			_stop_discovery_scan()
		return
	if discovery_client == null:
		var socket := PacketPeerUDP.new()
		if socket.bind(0, "0.0.0.0") != OK:
			discovered_hosts_label.text = "LAN discovery unavailable"
			return
		socket.set_broadcast_enabled(true)
		discovery_client = socket
		discovery_nonce = "%08x%08x" % [randi(), randi()]
		discovery_timer = 0.0
		discovery_started_ms = Time.get_ticks_msec()
	discovery_timer -= delta
	if discovery_timer <= 0.0:
		discovery_timer = DISCOVERY_INTERVAL
		var query := JSON.stringify([DISCOVERY_TAG, discovery_nonce]).to_utf8_buffer()
		for target in _discovery_targets():
			if discovery_client.set_dest_address(target, DISCOVERY_PORT) == OK:
				discovery_client.put_packet(query)
	_read_discovery_replies()
	var now := Time.get_ticks_msec()
	for ip in discovered_hosts.keys():
		if now - int(discovered_hosts[ip].seen) >= DISCOVERY_EXPIRY_MS:
			discovered_hosts[ip].button.queue_free()
			discovered_hosts.erase(ip)
	if not discovered_hosts.is_empty():
		discovered_hosts_label.text = "Nearby hosts"
	elif now - discovery_started_ms < DISCOVERY_EXPIRY_MS:
		discovered_hosts_label.text = "Searching for nearby hosts…"
	else:
		discovered_hosts_label.text = "No nearby hosts yet. Enter the host IP to join directly."


func _respond_to_discovery() -> void:
	for index in range(mini(discovery_host.get_available_packet_count(), 16)):
		var query: Variant = _read_discovery_packet(discovery_host)
		if not playable or not query is Array or query.size() != 2 or query[0] != DISCOVERY_TAG:
			continue
		if not query[1] is String or query[1].length() != 16 or not query[1].is_valid_hex_number():
			continue
		var ip := discovery_host.get_packet_ip()
		var reply_port := discovery_host.get_packet_port()
		if discovery_host.set_dest_address(ip, reply_port) != OK:
			continue
		var register: Resource = save_manager.loaded_file_register
		var title := str(register.get_data("title", "LAN world")).strip_edges().left(48)
		var version := str(ProjectSettings.get_setting("application/config/version", ""))
		var reply := JSON.stringify([DISCOVERY_TAG, query[1], PROTOCOL, version, title])
		discovery_host.put_packet(reply.to_utf8_buffer())


func _read_discovery_replies() -> void:
	for index in range(mini(discovery_client.get_available_packet_count(), 16)):
		var reply: Variant = _read_discovery_packet(discovery_client)
		if not reply is Array or reply.size() != 5 or reply[0] != DISCOVERY_TAG or reply[1] != discovery_nonce:
			continue
		if reply[2] != PROTOCOL or reply[3] != str(ProjectSettings.get_setting("application/config/version", "")) or not reply[4] is String:
			continue
		var ip := discovery_client.get_packet_ip()
		if discovery_client.get_packet_port() != DISCOVERY_PORT or not ip.is_valid_ip_address() or ":" in ip:
			continue
		if not discovered_hosts.has(ip):
			if discovered_hosts.size() >= 32:
				continue
			var button := Button.new()
			button.alignment = HORIZONTAL_ALIGNMENT_LEFT
			button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			button.pressed.connect(_join_discovered_host.bind(ip))
			discovered_hosts_list.add_child(button)
			discovered_hosts[ip] = {"button": button, "seen": 0}
		var title: String = reply[4].left(48).replace("\n", " ").replace("\r", " ").strip_edges()
		discovered_hosts[ip].button.text = "%s  •  %s" % [ip, title if not title.is_empty() else "LAN world"]
		discovered_hosts[ip].seen = Time.get_ticks_msec()


func _read_discovery_packet(socket: PacketPeerUDP) -> Variant:
	var packet := socket.get_packet()
	if packet.size() > 512:
		return null
	return JSON.parse_string(packet.get_string_from_utf8())


func _join_discovered_host(ip: String) -> void:
	address.text = ip
	_join()


func _peer_disconnected(id: int) -> void:
	terrain_transfers.erase(id)
	guest_edit_limits.erase(id)
	last_swing_time.erase(id)
	_drop_avatar(id)
	if hosting:
		_remove_peer.rpc(id)


@rpc("any_peer", "call_remote", "reliable")
func _hello(protocol: int, version: String) -> void:
	if not hosting:
		return
	var id := multiplayer.get_remote_sender_id()
	if protocol != PROTOCOL or version != str(ProjectSettings.get_setting("application/config/version")):
		_reject.rpc_id(id, "The host requires the same game and LAN mod versions.")
		return
	positions[id] = host_position
	if not creature_choices.has(id):
		creature_choices[id] = randi_range(0, CREATURE_MODELS.size() - 1)
	if playable:
		_send_world(id)


@rpc("authority", "call_remote", "reliable")
func _reject(reason: String) -> void:
	_end_session(reason)


func _world_quit() -> void:
	_save_guest_inventory()
	guest_inventory_live = false
	playable = false
	if panel.visible:
		suspended_menu = null
		_close_panel()
	_clear_avatars()
	var title_menu: Control = main.get_node_or_null("UI/MainMenu")
	if title_menu != null and title_menu.visible:
		if peer != null:
			_end_session("World closed. LAN session ended.")
		auto_host_suppressed = false
		return
	if hosting:
		terrain_transfers.clear()
		_suspend_world.rpc()


func _world_playable() -> void:
	playable = true
	block_types.clear()
	for block in world.get_block_types():
		block_types[block.id] = block
	if hosting:
		_publish_world()
	elif peer != null and follow_world and not loading:
		_enter_host_world.call_deferred(epoch)
	elif peer == null and not loading:
		follow_world = false
		var register: Resource = save_manager.loaded_file_register
		if not auto_host_suppressed and register != null and not register.get_data("lan_guest_world", false):
			_host()


func _publish_world() -> void:
	epoch += 1
	angles.clear()
	last_swing_time.clear()
	world_config.clear()
	var register: Resource = save_manager.loaded_file_register
	for key in REGISTER_KEYS:
		var value: Variant = register.get_data(key)
		if value != null:
			world_config[key] = value
	world_config["dimension"] = int(world.current_dimension)
	if int(world.current_dimension) == CHALLENGE_DIMENSION:
		world_config["leyline_challenge"] = str(main.get_node("%PlotManager").current_cutscene)
	world_config["lan_world_id"] = str(register.get_data("uuid", ""))
	var dimension_key := "%s/%s" % [world_config["lan_world_id"], world_config["dimension"]]
	# The base game regenerates these dimensions when the host enters them.
	if int(world.current_dimension) in [4, 5, 6, 9] or not host_edits_by_dimension.has(dimension_key):
		host_edits_by_dimension[dimension_key] = {"edits": {}, "pending": {}}
	edits = host_edits_by_dimension[dimension_key].edits
	pending_edits = host_edits_by_dimension[dimension_key].pending
	host_position = player.global_position
	for id in positions:
		positions[id] = host_position
		_send_world(id)


func _send_world(id: int) -> void:
	_offer_world.rpc_id(id, epoch, world_config, host_position)
	terrain_transfers[id] = {}
	var batch: Dictionary = {}
	for cell in edits:
		batch[cell] = edits[cell]
		if batch.size() == 64:
			_edit_batch.rpc_id(id, epoch, batch)
			batch.clear()
	if not batch.is_empty():
		_edit_batch.rpc_id(id, epoch, batch)


func _stream_saved_terrain() -> void:
	if terrain_transfers.is_empty():
		return
	var snapshot: Dictionary = {}
	var captured := false
	for id in terrain_transfers.keys():
		var transfer: Dictionary = terrain_transfers[id]
		if transfer.is_empty():
			if not captured:
				if not world.is_all_loaded():
					continue
				# Native save data includes saved and unloaded modified chunks as well as live edits.
				world.save_data(snapshot, "")
				captured = true
			var saved_world: Dictionary = snapshot["world"]
			transfer = {"world": saved_world, "coordinates": saved_world["chunk_block"].keys(), "next": 0}
			terrain_transfers[id] = transfer
		var keys: Array = transfer.coordinates
		var next: int = transfer.next
		var end := mini(next + CHUNKS_PER_TICK, keys.size())
		for index in range(next, end):
			var coordinate: Vector3i = keys[index]
			var saved_world: Dictionary = transfer.world
			var blocks: PackedInt32Array = saved_world["chunk_block"][coordinate]
			# Native chunk loading reads all four arrays together.
			var data := blocks.to_byte_array()
			data.append_array(saved_world["chunk_water"][coordinate])
			data.append_array(saved_world["chunk_water_awake"][coordinate])
			data.append_array(saved_world["chunk_fire"][coordinate])
			var bytes := data.compress(FileAccess.COMPRESSION_ZSTD)
			_saved_chunk.rpc_id(id, epoch, coordinate, bytes)
		if end == keys.size():
			_terrain_complete.rpc_id(id, epoch, keys.size())
			terrain_transfers.erase(id)
		else:
			transfer.next = end


@rpc("authority", "call_remote", "reliable")
func _saved_chunk(world_epoch: int, coordinate: Vector3i, bytes: PackedByteArray) -> void:
	if world_epoch != epoch or guest_terrain_ready or bytes.is_empty() or bytes.size() > CHUNK_SNAPSHOT_BYTES * 2:
		return
	var raw := bytes.decompress(CHUNK_SNAPSHOT_BYTES, FileAccess.COMPRESSION_ZSTD)
	if raw.size() == CHUNK_SNAPSHOT_BYTES:
		guest_saved_chunks[coordinate] = raw
		connect_deadline = Time.get_ticks_msec() + 30000


@rpc("authority", "call_remote", "reliable")
func _terrain_complete(world_epoch: int, chunk_count: int) -> void:
	if world_epoch != epoch or guest_terrain_ready:
		return
	if guest_saved_chunks.size() != chunk_count:
		_end_session("Could not receive all of the host's saved terrain.")
		return
	connect_deadline = 0
	guest_terrain_ready = true
	if not loading:
		_enter_host_world.call_deferred(world_epoch)


@rpc("authority", "call_remote", "reliable")
func _suspend_world() -> void:
	_clear_avatars()
	if follow_world and playable:
		host_suspended = not player.disabled
		player.disabled = true


@rpc("authority", "call_remote", "reliable")
func _offer_world(new_epoch: int, config: Dictionary, spawn: Vector3) -> void:
	if leaving_guest_world or new_epoch <= epoch or not spawn.is_finite():
		return
	if int(config.get("dimension", -1)) == CHALLENGE_DIMENSION:
		var challenge: String = config.get("leyline_challenge", "")
		if challenge.is_empty() or not main.get_node("%PlotManager").cutscenes.has(challenge):
			_end_session("The host did not provide a valid Leyline challenge room.")
			return
	epoch = new_epoch
	world_config = config
	host_position = spawn
	follow_world = true
	connect_deadline = Time.get_ticks_msec() + 30000
	guest_saved_chunks.clear()
	guest_world_edits.clear()
	guest_terrain_ready = false
	pending_edits.clear()
	_status("Receiving the host's saved terrain…")


func _enter_host_world(target_epoch: int) -> void:
	if peer == null or hosting or loading or leaving_guest_world or target_epoch != epoch or not guest_terrain_ready:
		return
	loading = true
	_close_panel()
	_status("Loading the host's world…")
	if playable:
		await main.quit_game(false, false)
	if peer == null:
		loading = false
		return
	if not guest_terrain_ready:
		loading = false
		return
	target_epoch = epoch
	save_manager.initialize_file()
	var register: Resource = save_manager.loaded_file_register
	for key in REGISTER_KEYS:
		if world_config.has(key):
			register.set_data(key, world_config[key])
	register.set_data("title", "LAN session")
	register.set_data("lan_guest_world", true)
	register.set_data("deleted", true)
	register.set_data("progression_disabled", true)
	var world_id: String = world_config.get("lan_world_id", "")
	guest_inventory_key = world_id.sha256_text() if not world_id.is_empty() else ""
	var saved_inventory := _load_guest_inventory()
	for key in saved_inventory:
		save_manager.loaded_file.data[key] = saved_inventory[key]
	_seed_guest_leyline(save_manager.loaded_file)
	save_manager.load_file(register, false)
	_apply_saved_terrain()
	_set_guest_quit_mode(true)
	guest_inventory_live = not guest_inventory_key.is_empty()
	inventory_save_timer = 0.0
	_restock_guest_kit()
	_save_guest_inventory()
	player.global_position = host_position
	player.velocity = Vector3.ZERO
	main.get_node("UI/MainMenu").deactivate()
	main.get_node("UI/SaveFileMenu").deactivate()
	main.get_node("AudioManager").stop_song(main.main_menu_music)
	await main.enter_game()
	loading = false
	if peer == null:
		return
	loaded_epoch = target_epoch
	host_suspended = false
	if epoch != loaded_epoch:
		_enter_host_world.call_deferred(epoch)
	else:
		_status("Joined the host's world.")


func _seed_guest_leyline(file: Resource) -> void:
	if int(world_config.get("dimension", -1)) == CHALLENGE_DIMENSION:
		var challenge: String = world_config.get("leyline_challenge", "")
		if not challenge.is_empty():
			file.set_data("plot/current_cutscene", challenge, true)


func _apply_saved_terrain() -> void:
	var blocks: Dictionary[Vector3i, PackedInt32Array] = {}
	var water: Dictionary[Vector3i, PackedByteArray] = {}
	var water_awake: Dictionary[Vector3i, PackedByteArray] = {}
	var fire: Dictionary[Vector3i, PackedByteArray] = {}
	var awake_start := CHUNK_BLOCK_BYTES + CHUNK_VOXELS
	var fire_start := awake_start + CHUNK_WATER_AWAKE_BYTES
	for coordinate in guest_saved_chunks:
		var data: PackedByteArray = guest_saved_chunks[coordinate]
		blocks[coordinate] = data.slice(0, CHUNK_BLOCK_BYTES).to_int32_array()
		water[coordinate] = data.slice(CHUNK_BLOCK_BYTES, awake_start)
		water_awake[coordinate] = data.slice(awake_start, fire_start)
		fire[coordinate] = data.slice(fire_start)
	world.load_region({"chunk_block": blocks, "chunk_water": water, "chunk_water_awake": water_awake, "chunk_fire": fire})
	pending_edits = guest_world_edits.duplicate()


func _restore_saved_leylines(coordinate: Vector3i, world_epoch: int) -> void:
	if peer == null or hosting or not follow_world or world_epoch != epoch:
		return
	if int(world.current_dimension) != int(world_config.get("dimension", -1)) or not guest_saved_chunks.has(coordinate):
		return
	var data: PackedByteArray = guest_saved_chunks[coordinate]
	var blocks := data.slice(0, CHUNK_BLOCK_BYTES).to_int32_array()
	var index := blocks.find(LEYLINE_BLOCK_ID)
	while index >= 0:
		@warning_ignore("integer_division")
		var cell := coordinate + Vector3i(index % 16, index / 256, (index / 16) % 16)
		if _is_leyline_cell(cell) and not is_instance_valid(world.get_living_block_at(Vector3(cell))):
			var scene: PackedScene = load(LEYLINE_SCENE)
			var leyline: Node3D = scene.instantiate()
			leyline.position = Vector3(cell)
			get_tree().root.add_child(leyline)
			leyline.register()
		index = blocks.find(LEYLINE_BLOCK_ID, index + 1)


func _on_leyline_node_added(node: Node) -> void:
	if peer != null and not hosting and follow_world and node.scene_file_path == LEYLINE_SCENE:
		_show_guest_leyline.call_deferred(node)


func _show_guest_leyline(node: Node) -> void:
	if is_instance_valid(node) and peer != null and not hosting and follow_world:
		node.get_node("%Sphere").show()
		node.get_node("%Light").show()
		node.get_node("%GlitchParticles").emitting = true


func _is_leyline_cell(cell: Vector3i) -> bool:
	var point := Vector3(cell)
	if not world.is_position_loaded(point):
		return false
	var block: Resource = world.get_block_type_at(point)
	return block != null and block.id == LEYLINE_BLOCK_ID


func _try_guest_leyline() -> void:
	if hosting or not playable or loading or host_suspended or loaded_epoch != epoch or panel.visible or get_tree().paused:
		return
	if player.disabled or player.dead or not player.movement_enabled or player.is_crouching or player.is_breaking_block:
		return
	var mouse_handler := get_tree().root.get_node_or_null("MouseHandler")
	if mouse_handler == null or not mouse_handler.fully_captured or not player.is_action_pressed_safe("interact"):
		return
	var data: Dictionary = player.get_interact_data()
	if not data.has("target_position"):
		return
	var cell := Vector3i(data.target_position)
	if _is_leyline_cell(cell):
		player.consumed_actions.append("interact")
		_request_leyline.rpc_id(1, epoch, cell)


@rpc("any_peer", "call_remote", "reliable")
func _request_leyline(world_epoch: int, cell: Vector3i) -> void:
	var id := multiplayer.get_remote_sender_id()
	if not hosting or not playable or world_epoch != epoch or not angles.has(id):
		return
	if (Vector3(cell) + Vector3.ONE * 0.5).distance_to(positions[id]) > LEYLINE_REQUEST_REACH:
		return
	if get_tree().paused or player.disabled:
		_leyline_message.rpc_id(id, "Wait for the host to finish their current action.")
		return
	if not world.is_position_loaded(Vector3(cell)):
		_leyline_message.rpc_id(id, "The host needs to load this Leyline's area first.")
		return
	if not _is_leyline_cell(cell):
		return
	var leyline: Node = world.get_living_block_at(Vector3(cell))
	if not is_instance_valid(leyline) or not leyline.can_currently_interact(player):
		_leyline_message.rpc_id(id, "This Leyline is unavailable in the host's world.")
		return
	_leyline_message.rpc_id(id, "The host is opening the Leyline.")
	leyline.interact(player)


func _build_leyline_notice() -> void:
	leyline_notice = Label.new()
	leyline_notice.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	leyline_notice.mouse_filter = Control.MOUSE_FILTER_IGNORE
	leyline_notice.add_theme_font_size_override("font_size", 10)
	leyline_notice.hide()
	main.get_node("UI").add_child(leyline_notice)
	leyline_notice.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	leyline_notice.position.y -= 40


@rpc("authority", "call_remote", "reliable")
func _leyline_message(message: String) -> void:
	leyline_notice.text = message
	leyline_notice.reset_size()
	leyline_notice.position.x = (get_viewport().get_visible_rect().size.x - leyline_notice.size.x) * 0.5
	leyline_notice_time = 4.0
	leyline_notice.show()


func _filter_guest_save_entry(entry: Node) -> void:
	if not is_instance_valid(entry):
		return
	var register: Resource = entry.get("save_file_register")
	if register != null and register.get_data("lan_guest_world", false):
		entry.hide()


func _set_guest_quit_mode(guest: bool) -> void:
	var game_menu := main.get_node("UI/GameMenu")
	var button: Button = game_menu.get_node("%QuitButton")
	var original := Callable(main, "_on_game_menu_quit_requested")
	if guest and not game_menu.quit_requested.is_connected(_leave_guest_world):
		if game_menu.quit_requested.is_connected(original):
			game_menu.quit_requested.disconnect(original)
		original_quit_label = button.text
		button.text = "leave LAN world"
		game_menu.quit_requested.connect(_leave_guest_world)
	elif not guest and game_menu.quit_requested.is_connected(_leave_guest_world):
		game_menu.quit_requested.disconnect(_leave_guest_world)
		if not game_menu.quit_requested.is_connected(original):
			game_menu.quit_requested.connect(original)
		button.text = original_quit_label


func _leave_guest_world() -> void:
	if leaving_guest_world or loading or not playable:
		return
	leaving_guest_world = true
	var game_menu := main.get_node("UI/GameMenu")
	var title_menu := main.get_node("UI/MainMenu")
	var transition := main.get_node("TransitionLayer/Transition")
	game_menu.deactivate()
	await transition.open()
	main.get_node("AudioManager").play_song(main.main_menu_music, 100)
	title_menu.open()
	game_menu.close()
	await main.quit_game(false, false)
	_set_guest_quit_mode(false)
	await transition.close()
	title_menu.activate()
	leaving_guest_world = false


func _restock_guest_kit() -> void:
	var inventories: Array[Node] = []
	for node_name in INVENTORY_NODES:
		inventories.append(player.get_node("%" + node_name))
	for path in STARTER_ITEMS:
		var item: Resource = load(path)
		if not _refill_owned_item(inventories, item):
			_add_missing_item(item)


func _refill_owned_item(inventories: Array[Node], item: Resource) -> bool:
	for inventory in inventories:
		for state in inventory.items:
			if state == null or state.id != item.id or state.count == 0:
				continue
			state.durability = item.max_durability
			return true
	return false


func _add_missing_item(item: Resource) -> void:
	for name in ["Hotbar", "Inventory"]:
		var inventory := player.get_node("%" + name)
		var slot: int = inventory.items.find(null)
		if slot >= 0:
			var state: Object = ClassDB.instantiate("ItemState")
			state.initialize(item)
			inventory.set_item(slot, state)
			return


func _load_guest_inventory() -> Dictionary:
	if guest_inventory_key.is_empty():
		return {}
	if guest_inventory_key == guest_inventory_cache_key:
		return guest_inventory_cache.duplicate(true)
	var file := FileAccess.open(INVENTORY_DIR.path_join(guest_inventory_key + ".dat"), FileAccess.READ)
	var data: Variant = file.get_var(false) if file != null else null
	if data is Dictionary:
		return data
	return {}


func _save_guest_inventory() -> void:
	if not guest_inventory_live or not is_instance_valid(player) or not is_instance_valid(save_manager):
		return
	var snapshot: Resource = save_manager.loaded_file.get_script().new()
	for node_name in INVENTORY_NODES:
		player.get_node("%" + node_name).preserve_save(snapshot, "player")
	snapshot.set_data("node/player/held_item_index", player.held_item_index, true)
	if guest_inventory_cache_key != guest_inventory_key or guest_inventory_cache != snapshot.data:
		guest_inventory_cache_key = guest_inventory_key
		guest_inventory_cache = snapshot.data
		inventory_save_pending = true
	if inventory_save_pending:
		_write_guest_inventory()


func _write_guest_inventory() -> void:
	var directory := ProjectSettings.globalize_path(INVENTORY_DIR)
	var error := DirAccess.make_dir_recursive_absolute(directory)
	if error == OK:
		var path := directory.path_join(guest_inventory_cache_key + ".dat")
		var temporary := path + ".tmp"
		var file := FileAccess.open(temporary, FileAccess.WRITE)
		if file == null:
			error = FileAccess.get_open_error()
		else:
			var stored := file.store_var(guest_inventory_cache, false)
			file.close()
			error = DirAccess.rename_absolute(temporary, path) if stored else ERR_CANT_CREATE
	if error == OK:
		inventory_save_pending = false
	else:
		push_warning("Lucid LAN could not save guest inventory: %s" % error_string(error))


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		_save_guest_inventory()


func _build_host_arrow() -> void:
	var anchor := Control.new()
	anchor.name = "LanHostIndicator"
	anchor.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main.get_node("UI").add_child(anchor)
	anchor.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	anchor.position.y = 18.0
	host_arrow = Node2D.new()
	host_arrow.hide()
	anchor.add_child(host_arrow)
	var outline := Polygon2D.new()
	outline.polygon = PackedVector2Array([Vector2(0, -7), Vector2(5, 5), Vector2(0, 2), Vector2(-5, 5)])
	outline.color = Color("#142629")
	host_arrow.add_child(outline)
	var arrow := Polygon2D.new()
	arrow.polygon = PackedVector2Array([Vector2(0, -5), Vector2(3, 3), Vector2(0, 1), Vector2(-3, 3)])
	arrow.color = Color("#91eff2")
	host_arrow.add_child(arrow)


func _update_host_arrow() -> void:
	if host_arrow == null:
		return
	var guest_world_ready := not host_suspended and loaded_epoch == epoch
	var has_target := not angles.is_empty() if hosting else guest_world_ready
	host_arrow.visible = peer != null and playable and not loading and has_target
	if not host_arrow.visible:
		return
	var target := host_position
	if hosting:
		target = Vector3.ZERO
		# A guest gets an angle only after sending a pose for the current world.
		for id in angles:
			target += positions[id]
		target /= float(angles.size())
	var offset := target - player.global_position
	var camera := player.get_viewport().get_camera_3d()
	var right := camera.global_basis.x if camera != null else player.get_node("%RotationPivot").global_basis.x as Vector3
	right.y = 0.0
	if right.is_zero_approx():
		return
	right = right.normalized()
	var forward := Vector3.UP.cross(right)
	var direction := Vector2(offset.dot(right), -offset.dot(forward))
	if direction.length_squared() < 0.01:
		direction = Vector2(0, -signf(offset.y))
	if not direction.is_zero_approx():
		host_arrow.rotation = direction.angle() + PI / 2.0


func _physics_process(delta: float) -> void:
	if peer == null:
		return
	if connect_deadline > 0 and Time.get_ticks_msec() >= connect_deadline:
		_end_session("Connection timed out.")
		return
	if not playable or loading:
		return
	send_timer += delta
	if send_timer < SEND_INTERVAL:
		return
	send_timer = 0.0
	var yaw: float = player.get_node("%RotationPivot").global_rotation.y
	if hosting:
		_stream_saved_terrain()
		_flush_edits()
		host_position = player.global_position
		var poses: Dictionary = {1: [host_position, yaw, creature_choices[1]]}
		for id in angles:
			poses[id] = [positions[id], angles[id], creature_choices[id]]
		for id in positions:
			_snapshot.rpc_id(id, epoch, poses)
		_show_poses(poses)
	elif loaded_epoch == epoch and int(world.current_dimension) == int(world_config.get("dimension", -1)):
		_flush_edits()
		if not player.disabled:
			_guest_pose.rpc_id(1, epoch, player.global_position, yaw)


@rpc("any_peer", "call_remote", "unreliable_ordered", 1)
func _guest_pose(world_epoch: int, position: Vector3, yaw: float) -> void:
	var id := multiplayer.get_remote_sender_id()
	if hosting and playable and world_epoch == epoch and positions.has(id) and position.is_finite() and is_finite(yaw):
		positions[id] = position
		angles[id] = yaw


@rpc("authority", "call_remote", "unreliable_ordered", 1)
func _snapshot(world_epoch: int, poses: Dictionary) -> void:
	if world_epoch != epoch or not poses.has(1):
		return
	host_position = poses[1][0]
	if playable and not loading and loaded_epoch == epoch:
		_show_poses(poses)


func _show_poses(poses: Dictionary) -> void:
	for id in avatars.keys():
		if not poses.has(id):
			_drop_avatar(id, false)
	for id in poses:
		if id == multiplayer.get_unique_id():
			continue
		if not avatars.has(id):
			var avatar := _make_avatar(id, poses[id][2])
			main.add_child(avatar)
			avatar.global_position = poses[id][0]
			avatar.rotation.y = poses[id][1]
			avatars[id] = avatar
		avatar_targets[id] = poses[id]


func _make_avatar(id: int, choice: int) -> Node3D:
	var avatar := Node3D.new()
	var visual := Node3D.new()
	visual.name = "Creature"
	avatar.add_child(visual)
	var scene: PackedScene
	if choice >= 0 and choice < CREATURE_MODELS.size() and ResourceLoader.exists(CREATURE_MODELS[choice]):
		scene = load(CREATURE_MODELS[choice]) as PackedScene
	if scene != null:
		var model := scene.instantiate() as Node3D
		var normalized := Node3D.new()
		visual.add_child(normalized)
		normalized.add_child(model)
		var bounds := _model_bounds(model, Transform3D.IDENTITY)
		var longest := maxf(bounds.size.x, maxf(bounds.size.y, bounds.size.z))
		if longest > 0.01:
			normalized.scale *= 1.4 / longest
			var base := bounds.position + Vector3(bounds.size.x * 0.5, 0.0, bounds.size.z * 0.5)
			normalized.position = -base * (1.4 / longest)
	else:
		var marker := MeshInstance3D.new()
		var capsule := CapsuleMesh.new()
		capsule.radius = 0.3
		capsule.height = 1.4
		marker.mesh = capsule
		marker.position.y = 0.7
		visual.add_child(marker)
	var label := Label3D.new()
	label.text = "Host" if id == 1 else "LAN player %s" % id
	label.position.y = 1.7
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.pixel_size = 0.004
	avatar.add_child(label)
	return avatar


func _model_bounds(node: Node3D, parent_transform: Transform3D) -> AABB:
	var transform := parent_transform * node.transform
	var bounds := AABB()
	if node is MeshInstance3D and node.mesh != null:
		bounds = transform * node.get_aabb()
	for child in node.get_children():
		if child is Node3D:
			var child_bounds := _model_bounds(child, transform)
			if child_bounds.size.length_squared() > 0.0:
				bounds = bounds.merge(child_bounds) if bounds.size.length_squared() > 0.0 else child_bounds
	return bounds


func _process(delta: float) -> void:
	_poll_discovery(delta)
	_update_host_arrow()
	if peer != null and Input.is_action_just_pressed("attack"):
		_try_local_melee()
	if peer != null and InputMap.has_action("interact") and Input.is_action_just_pressed("interact"):
		_try_guest_leyline()
	if leyline_notice_time > 0.0:
		leyline_notice_time -= delta
		if leyline_notice_time <= 0.0:
			leyline_notice.hide()
	if guest_inventory_live and playable and not loading:
		inventory_save_timer += delta
		if inventory_save_timer >= INVENTORY_SAVE_INTERVAL:
			inventory_save_timer = 0.0
			_save_guest_inventory()
	var weight := 1.0 - exp(-18.0 * delta)
	var time := Time.get_ticks_msec() * 0.001
	for id in avatars:
		var avatar: Node3D = avatars[id]
		var target: Vector3 = avatar_targets[id][0]
		var distance := avatar.global_position.distance_to(target)
		avatar.global_position = target if distance > 6.0 else avatar.global_position.lerp(target, weight)
		avatar.rotation.y = lerp_angle(avatar.rotation.y, avatar_targets[id][1], weight)
		var visual: Node3D = avatar.get_node("Creature")
		var stride := clampf(distance * 3.0, 0.0, 1.0)
		var step := time * 15.0 + float(id % 11)
		visual.position.y = sin(time * 3.0) * 0.018 + absf(sin(step)) * 0.13 * stride
		visual.rotation.z = sin(step) * 0.12 * stride


@rpc("authority", "call_remote", "reliable")
func _remove_peer(id: int) -> void:
	_drop_avatar(id)


func _drop_avatar(id: int, forget: bool = true) -> void:
	if avatars.has(id):
		avatars[id].queue_free()
		avatars.erase(id)
	avatar_targets.erase(id)
	if forget:
		positions.erase(id)
		angles.erase(id)
		creature_choices.erase(id)


func _clear_avatars() -> void:
	for id in avatars.keys():
		_drop_avatar(id, false)


func _clear_presence() -> void:
	_clear_avatars()
	positions.clear()
	angles.clear()
	guest_edit_limits.clear()
	last_swing_time.clear()
	creature_choices.clear()


func _try_local_melee() -> void:
	if peer == null or not playable or loading or host_suspended or panel.visible or get_tree().paused:
		return
	if (not hosting and loaded_epoch != epoch) or player.disabled or player.dead or not player.movement_enabled or player.is_interacting():
		return
	var mouse_handler := get_tree().root.get_node_or_null("MouseHandler")
	if mouse_handler == null or not mouse_handler.fully_captured:
		return
	var ray: RayCast3D = player.get_node("%InteractRayCast3D")
	ray.force_raycast_update()
	var origin := ray.global_position
	var endpoint := ray.to_global(ray.target_position)
	var limit := minf(MELEE_REACH, origin.distance_to(endpoint))
	if ray.is_colliding():
		limit = minf(limit, origin.distance_to(ray.get_collision_point()))
	endpoint = origin + origin.direction_to(endpoint) * limit
	if hosting:
		_resolve_melee(1, origin, endpoint)
	else:
		_request_melee.rpc_id(1, epoch, origin, endpoint)


@rpc("any_peer", "call_remote", "reliable")
func _request_melee(world_epoch: int, origin: Vector3, endpoint: Vector3) -> void:
	var id := multiplayer.get_remote_sender_id()
	if hosting and playable and world_epoch == epoch and angles.has(id):
		_resolve_melee(id, origin, endpoint)


func _resolve_melee(attacker: int, origin: Vector3, endpoint: Vector3) -> void:
	if not origin.is_finite() or not endpoint.is_finite():
		return
	var length := origin.distance_to(endpoint)
	var feet: Vector3 = player.global_position if attacker == 1 else positions[attacker]
	if length < 0.01 or length > MELEE_REACH + 0.02 or origin.distance_to(feet) > 2.5:
		return
	var now := Time.get_ticks_msec()
	if now - int(last_swing_time.get(attacker, -MELEE_COOLDOWN_MS)) < MELEE_COOLDOWN_MS:
		return
	last_swing_time[attacker] = now
	var targets := {1: player.global_position}
	for id in angles:
		targets[id] = positions[id]
	targets.erase(attacker)
	var impact := endpoint
	var victim := 0
	for id in targets:
		var intersection: Variant = _melee_intersection(origin, impact, targets[id], MELEE_HIT_RADIUS)
		if intersection is Vector3:
			impact = intersection
			victim = id
	if victim == 0 or not _melee_path_clear(origin, impact):
		return
	if victim == 1:
		_receive_melee(epoch, origin, endpoint)
	else:
		_receive_melee.rpc_id(victim, epoch, origin, endpoint)


func _melee_intersection(origin: Vector3, endpoint: Vector3, feet: Vector3, hit_radius: float) -> Variant:
	var center := feet + MELEE_BODY_OFFSET
	if origin.distance_squared_to(center) <= hit_radius * hit_radius:
		return origin
	var hit := Geometry3D.segment_intersects_sphere(origin, endpoint, center, hit_radius)
	return null if hit.is_empty() else hit[0]


func _melee_path_clear(origin: Vector3, endpoint: Vector3) -> bool:
	var steps := maxi(1, ceili(origin.distance_to(endpoint) * 10.0))
	for step in range(1, steps):
		var point := origin.lerp(endpoint, float(step) / steps)
		if world.is_position_loaded(point) and world.is_block_solid_at(point):
			return false
	return true


@rpc("authority", "call_remote", "reliable")
func _receive_melee(world_epoch: int, origin: Vector3, endpoint: Vector3) -> void:
	if not playable or loading or world_epoch != epoch or (not hosting and (loaded_epoch != epoch or host_suspended)):
		return
	if player.dead or player.disabled or player.direct_damage_cooldown or player.invincible or player.invincible_temporary:
		return
	var impact: Variant = _melee_intersection(origin, endpoint, player.global_position, MELEE_HIT_RADIUS + 0.2)
	if not impact is Vector3 or not _melee_path_clear(origin, impact):
		return
	player.attacked(null, MELEE_DAMAGE, impact)


func _block_placed(position: Vector3, changed_radius: int) -> void:
	if not _sync_single_block(changed_radius):
		return
	var block: Resource = world.get_block_type_at(position)
	if block != null:
		_send_local_edit(position, block.id)


func _block_broken(position: Vector3, changed_radius: int) -> void:
	if _sync_single_block(changed_radius):
		_send_local_edit(position, AIR_BLOCK_ID)


func _sync_single_block(changed_radius: int) -> bool:
	return peer != null and playable and not loading and not applying_edit and changed_radius == 1


func _send_local_edit(position: Vector3, block_id: int) -> void:
	var cell := Vector3i(position.floor())
	if hosting:
		pending_edits.erase(cell)
		_record_edit(cell, block_id)
	elif loaded_epoch == epoch:
		_guest_edit.rpc_id(1, epoch, cell, block_id)


@rpc("any_peer", "call_remote", "reliable")
func _guest_edit(world_epoch: int, cell: Vector3i, block_id: int) -> void:
	var id := multiplayer.get_remote_sender_id()
	var point := Vector3(cell)
	if not hosting or not playable or world_epoch != epoch or not positions.has(id):
		return
	if (block_id != AIR_BLOCK_ID and not block_types.has(block_id)) or point.distance_to(positions[id]) > 9.0:
		return
	var now := Time.get_ticks_msec()
	var window: Array = guest_edit_limits.get(id, [now, 0])
	if now - int(window[0]) >= 1000:
		window = [now, 0]
	if int(window[1]) >= GUEST_EDITS_PER_SECOND:
		return
	window[1] += 1
	guest_edit_limits[id] = window
	if not world.is_position_loaded(point):
		_record_edit(cell, block_id)
		pending_edits[cell] = block_id
	elif _apply_edit(cell, block_id):
		pending_edits.erase(cell)
		_record_edit(cell, block_id)


func _record_edit(cell: Vector3i, block_id: int) -> void:
	if edits.size() >= MAX_EDITS and not edits.has(cell):
		var oldest: Vector3i = edits.keys()[0]
		edits.erase(oldest)
		pending_edits.erase(oldest)
	edits[cell] = block_id
	for id in positions:
		_edit_batch.rpc_id(id, epoch, {cell: block_id})


@rpc("authority", "call_remote", "reliable")
func _edit_batch(world_epoch: int, batch: Dictionary) -> void:
	if world_epoch == epoch:
		for cell in batch:
			if guest_world_edits.size() >= MAX_EDITS and not guest_world_edits.has(cell):
				guest_world_edits.erase(guest_world_edits.keys()[0])
			guest_world_edits[cell] = batch[cell]
			if pending_edits.size() >= MAX_EDITS and not pending_edits.has(cell):
				pending_edits.erase(pending_edits.keys()[0])
			pending_edits[cell] = batch[cell]


func _flush_edits() -> void:
	var applied := 0
	for cell in pending_edits.keys():
		if applied >= 32:
			break
		if world.is_position_loaded(Vector3(cell)):
			var success := _apply_edit(cell, pending_edits[cell])
			pending_edits.erase(cell)
			if hosting and not success:
				var current: Resource = world.get_block_type_at(Vector3(cell))
				if current != null:
					_record_edit(cell, current.id)
			applied += 1


func _apply_edit(cell: Vector3i, block_id: int) -> bool:
	var point := Vector3(cell)
	if (block_id != AIR_BLOCK_ID and not block_types.has(block_id)) or not world.is_position_loaded(point):
		return false
	var current: Resource = world.get_block_type_at(point)
	if current == null:
		return false
	if current.id == block_id:
		return true
	if hosting and current.unbreakable and not main.get("creative"):
		return false
	applying_edit = true
	# Incoming updates describe the final cell. A skipped intermediate break
	# must not prevent a replacement from clearing the old block.
	if current.id != AIR_BLOCK_ID:
		world.break_block_at(point, false, true)
	if block_id != AIR_BLOCK_ID:
		world.place_block_at(point, block_types[block_id], false, true)
	applying_edit = false
	return world.get_block_type_at(point).id == block_id
