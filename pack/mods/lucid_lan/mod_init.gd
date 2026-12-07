extends Node

const PORT := 27631
const DISCOVERY_PORT := 27632
const DISCOVERY_TAG := "lucid-lan-discovery-v1"
const DISCOVERY_INTERVAL := 1.25
const DISCOVERY_EXPIRY_MS := 4500
const PROTOCOL := 3
const WALL_LAYER := 1 << 19
const MIN_ZONE_RADIUS := 8.0
const MAX_ZONE_RADIUS := 48.0
const CHUNK_WIDTH := 16.0
const MAX_EDITS := 8192
const SEND_INTERVAL := 1.0 / 15.0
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
var playable := false
var loading := false
var follow_world := false
var epoch := 0
var loaded_epoch := 0
var radius := MAX_ZONE_RADIUS
var center := Vector3.ZERO
var host_position := Vector3.ZERO
var world_config: Dictionary = {}
var avatars: Dictionary = {}
var avatar_targets: Dictionary = {}
var creature_choices: Dictionary = {}
var positions: Dictionary = {}
var angles: Dictionary = {}
var last_edit_time: Dictionary = {}
var block_types: Dictionary = {}
var edits: Dictionary = {}
var pending_edits: Dictionary = {}
var applying_edit := false
var walls: StaticBody3D
var prior_wall_mask := false
var send_timer := 0.0
var connect_deadline := 0
var host_suspended := false
var restore_mouse_capture := false
var panel: Window
var address: LineEdit
var local_ip_label: Label
var discovered_hosts_label: Label
var discovered_hosts_list: VBoxContainer
var discovery_host: PacketPeerUDP
var discovery_client: PacketPeerUDP
var discovery_nonce := ""
var discovery_timer := 0.0
var discovered_hosts: Dictionary = {}
var status: Label
var zone_size: SpinBox
var host_button: Button
var join_button: Button
var disconnect_button: Button
var back_button: Button
var menu_entry: Button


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
	world.block_placed.connect(_block_changed)
	world.block_broken.connect(_block_changed)
	multiplayer.peer_disconnected.connect(_peer_disconnected)
	multiplayer.connected_to_server.connect(_connected)
	multiplayer.connection_failed.connect(_connection_failed)
	multiplayer.server_disconnected.connect(_server_disconnected)
	_build_panel()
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
	panel = Window.new()
	panel.title = "LAN Multiplayer"
	panel.visible = false
	panel.transient = true
	panel.exclusive = true
	panel.unresizable = true
	panel.close_requested.connect(_close_panel)
	panel.window_input.connect(_panel_input)
	add_child(panel)
	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_MINSIZE, 12)
	panel.add_child(margin)
	var controls := VBoxContainer.new()
	margin.add_child(controls)
	address = LineEdit.new()
	address.placeholder_text = "Host IPv4 address or hostname"
	address.text = "127.0.0.1"
	controls.add_child(address)
	zone_size = SpinBox.new()
	zone_size.prefix = "Zone half-width "
	zone_size.suffix = "blocks"
	zone_size.min_value = MIN_ZONE_RADIUS
	zone_size.max_value = MAX_ZONE_RADIUS
	zone_size.value = radius
	zone_size.value_changed.connect(_resize_zone)
	controls.add_child(zone_size)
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
	if panel.visible or not main.get("loaded"):
		return
	menu_entry = entry
	if peer == null or hosting:
		_update_zone_limit(peer == null)
	_update_menu_controls()
	_refresh_local_ips()
	var mouse_handler := get_tree().root.get_node_or_null("MouseHandler")
	restore_mouse_capture = mouse_handler != null and mouse_handler.captured
	if mouse_handler != null:
		mouse_handler.release()
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	panel.popup_centered(Vector2i(290, 208))
	if address.visible:
		address.grab_focus()
	else:
		back_button.grab_focus()


func _update_menu_controls() -> void:
	var can_join: bool = not playable and not world.load_enabled and peer == null
	address.visible = can_join
	join_button.visible = can_join
	host_button.visible = playable and peer == null
	zone_size.visible = host_button.visible or hosting
	disconnect_button.visible = peer != null
	discovered_hosts_label.visible = can_join
	discovered_hosts_list.visible = can_join


func _refresh_local_ips() -> void:
	var addresses := PackedStringArray()
	for ip in IP.get_local_addresses():
		if ip.is_valid_ip_address() and ":" not in ip and not ip.begins_with("127."):
			addresses.append(ip)
	if addresses.is_empty():
		local_ip_label.text = "This computer has no LAN IPv4 address"
	else:
		var heading := "Your LAN IP" if addresses.size() == 1 else "Your LAN IPs"
		local_ip_label.text = "%s\n%s" % [heading, "\n".join(addresses)]


func _panel_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel") or (
		event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F8
	):
		panel.set_input_as_handled()
		_close_panel()


func _input(event: InputEvent) -> void:
	if panel == null or not main.get("loaded"):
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


func _resize_zone(value: float) -> void:
	if peer == null or hosting:
		radius = value


func _update_zone_limit(use_maximum: bool) -> void:
	var render_distance: float = world.instance_radius
	var corner_factor := sqrt(3.0) if render_distance <= 112.0 else sqrt(4.25)
	# The voxel engine excludes chunk origins exactly on its radius.
	var chunk_steps := ceilf(render_distance / (CHUNK_WIDTH * corner_factor)) - 1.0
	var limit := clampf(chunk_steps * CHUNK_WIDTH, MIN_ZONE_RADIUS, MAX_ZONE_RADIUS)
	zone_size.max_value = limit
	if use_maximum:
		zone_size.value = limit
	radius = minf(zone_size.value, limit)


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
	_update_zone_limit(false)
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
	_clear_presence()
	_remove_walls()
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
	edits.clear()
	pending_edits.clear()
	zone_size.editable = true
	_status(message)


func _start_discovery_host() -> void:
	var socket := PacketPeerUDP.new()
	if socket.bind(DISCOVERY_PORT, "0.0.0.0") == OK:
		discovery_host = socket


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
	discovery_timer -= delta
	if discovery_timer <= 0.0:
		discovery_timer = DISCOVERY_INTERVAL
		var query := JSON.stringify([DISCOVERY_TAG, discovery_nonce]).to_utf8_buffer()
		for target in ["255.255.255.255", "127.0.0.1"]:
			if discovery_client.set_dest_address(target, DISCOVERY_PORT) == OK:
				discovery_client.put_packet(query)
	_read_discovery_replies()
	var now := Time.get_ticks_msec()
	for ip in discovered_hosts.keys():
		if now - int(discovered_hosts[ip].seen) >= DISCOVERY_EXPIRY_MS:
			discovered_hosts[ip].button.queue_free()
			discovered_hosts.erase(ip)
	discovered_hosts_label.text = "Nearby hosts" if not discovered_hosts.is_empty() else "Searching for nearby hosts…"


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
	last_edit_time.erase(id)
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
	angles[id] = 0.0
	if not creature_choices.has(id):
		creature_choices[id] = randi_range(0, CREATURE_MODELS.size() - 1)
	if playable:
		_send_world(id)


@rpc("authority", "call_remote", "reliable")
func _reject(reason: String) -> void:
	_end_session(reason)


func _world_quit() -> void:
	playable = false
	_clear_avatars()
	_remove_walls()
	if hosting:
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


func _publish_world() -> void:
	epoch += 1
	edits.clear()
	pending_edits.clear()
	world_config.clear()
	var register: Resource = save_manager.loaded_file_register
	for key in REGISTER_KEYS:
		var value: Variant = register.get_data(key)
		if value != null:
			world_config[key] = value
	world_config["dimension"] = int(world.current_dimension)
	host_position = player.global_position
	for id in positions:
		positions[id] = host_position
		_send_world(id)


func _send_world(id: int) -> void:
	_offer_world.rpc_id(id, epoch, world_config, host_position, radius)
	var batch: Dictionary = {}
	for cell in edits:
		batch[cell] = edits[cell]
		if batch.size() == 64:
			_edit_batch.rpc_id(id, epoch, batch)
			batch.clear()
	if not batch.is_empty():
		_edit_batch.rpc_id(id, epoch, batch)


@rpc("authority", "call_remote", "reliable")
func _suspend_world() -> void:
	_clear_avatars()
	if follow_world and playable:
		host_suspended = not player.disabled
		player.disabled = true


@rpc("authority", "call_remote", "reliable")
func _offer_world(new_epoch: int, config: Dictionary, spawn: Vector3, half_width: float) -> void:
	if new_epoch <= epoch or not spawn.is_finite():
		return
	epoch = new_epoch
	world_config = config
	host_position = spawn
	center = spawn
	radius = clampf(half_width, MIN_ZONE_RADIUS, MAX_ZONE_RADIUS)
	follow_world = true
	connect_deadline = 0
	zone_size.editable = false
	pending_edits.clear()
	_close_panel()
	if not loading:
		_enter_host_world.call_deferred(new_epoch)


func _enter_host_world(target_epoch: int) -> void:
	if peer == null or hosting or loading or target_epoch != epoch:
		return
	loading = true
	_status("Loading the host's zone…")
	if playable:
		await main.quit_game(false, false)
	if peer == null:
		loading = false
		return
	target_epoch = epoch
	save_manager.initialize_file()
	var register: Resource = save_manager.loaded_file_register
	for key in REGISTER_KEYS:
		if world_config.has(key):
			register.set_data(key, world_config[key])
	register.set_data("title", "LAN session")
	register.set_data("progression_disabled", true)
	save_manager.load_file(register, false)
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
		_status("Joined. Stay within the host's zone.")


func _physics_process(delta: float) -> void:
	if peer == null:
		return
	if connect_deadline > 0 and Time.get_ticks_msec() >= connect_deadline:
		_end_session("Connection timed out.")
		return
	if not playable or loading:
		return
	if not hosting and loaded_epoch == epoch and int(world.current_dimension) == int(world_config.get("dimension", -1)):
		_update_walls()
		_keep_inside_zone()
		_flush_edits()
	send_timer += delta
	if send_timer < SEND_INTERVAL:
		return
	send_timer = 0.0
	var yaw: float = player.get_node("%RotationPivot").global_rotation.y
	if hosting:
		_update_zone_limit(false)
		host_position = player.global_position
		var poses: Dictionary = {1: [host_position, yaw, creature_choices[1]]}
		for id in positions:
			if _inside(positions[id], host_position, radius):
				poses[id] = [positions[id], angles[id], creature_choices[id]]
			else:
				_drop_avatar(id, false)
		for id in positions:
			_snapshot.rpc_id(id, epoch, radius, poses)
		_show_poses(poses)
	elif loaded_epoch == epoch and not player.disabled:
		_guest_pose.rpc_id(1, epoch, player.global_position, yaw)


@rpc("any_peer", "call_remote", "unreliable_ordered", 1)
func _guest_pose(world_epoch: int, position: Vector3, yaw: float) -> void:
	var id := multiplayer.get_remote_sender_id()
	if hosting and playable and world_epoch == epoch and positions.has(id) and position.is_finite() and is_finite(yaw):
		if _inside(position, player.global_position, radius + 1.0):
			positions[id] = position
			angles[id] = yaw


@rpc("authority", "call_remote", "unreliable_ordered", 1)
func _snapshot(world_epoch: int, half_width: float, poses: Dictionary) -> void:
	if world_epoch != epoch or not poses.has(1):
		return
	host_position = poses[1][0]
	center = host_position
	radius = clampf(half_width, MIN_ZONE_RADIUS, MAX_ZONE_RADIUS)
	if playable and not loading and loaded_epoch == epoch:
		_show_poses(poses)


func _inside(point: Vector3, zone_center: Vector3, half_width: float) -> bool:
	var offset := (point - zone_center).abs()
	return maxf(offset.x, maxf(offset.y, offset.z)) <= half_width


func _update_walls() -> void:
	if walls == null:
		walls = StaticBody3D.new()
		walls.collision_layer = WALL_LAYER
		walls.collision_mask = 0
		main.add_child(walls)
		prior_wall_mask = (player.collision_mask & WALL_LAYER) != 0
		player.collision_mask |= WALL_LAYER
		for index in range(6):
			var collider := CollisionShape3D.new()
			collider.shape = BoxShape3D.new()
			walls.add_child(collider)
	walls.global_position = center
	for index in range(6):
		var axis := index / 2
		var collider: CollisionShape3D = walls.get_child(index)
		var size := Vector3.ONE * (radius * 2.0 + 2.0)
		var offset := Vector3.ZERO
		size[axis] = 1.0
		offset[axis] = (radius + 0.5) * (-1.0 if index % 2 == 0 else 1.0)
		if collider.shape.size != size:
			collider.shape.size = size
		collider.position = offset


func _keep_inside_zone() -> void:
	var bounds := Vector3.ONE * (radius - 1.5)
	var at := player.global_position
	var corrected := at.clamp(center - bounds, center + bounds)
	if corrected.is_equal_approx(at):
		return
	if at.distance_to(center) > radius * 2.0 or not world.is_position_loaded(corrected) or world.is_block_solid_at(corrected):
		corrected = host_position
	player.global_position = corrected
	for axis in range(3):
		if not is_equal_approx(corrected[axis], at[axis]):
			player.velocity[axis] = 0.0
	player.reset_physics_interpolation()


func _remove_walls() -> void:
	if is_instance_valid(walls):
		walls.collision_layer = 0
		walls.queue_free()
		walls = null
		if not prior_wall_mask:
			player.collision_mask &= ~WALL_LAYER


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
	last_edit_time.clear()
	creature_choices.clear()


func _block_changed(position: Vector3, changed_radius: int) -> void:
	if peer == null or loading or not playable or applying_edit or changed_radius != 1:
		return
	var block: Resource = world.get_block_type_at(position)
	if block == null:
		return
	var cell := Vector3i(position.floor())
	if hosting:
		_record_edit(cell, block.id)
	elif loaded_epoch == epoch and _inside(position, center, radius):
		_guest_edit.rpc_id(1, epoch, cell, block.id)


@rpc("any_peer", "call_remote", "reliable")
func _guest_edit(world_epoch: int, cell: Vector3i, block_id: int) -> void:
	var id := multiplayer.get_remote_sender_id()
	var point := Vector3(cell)
	if not hosting or not playable or world_epoch != epoch or not positions.has(id):
		return
	if not _inside(point, player.global_position, radius) or point.distance_to(positions[id]) > 9.0:
		return
	var now := Time.get_ticks_msec()
	if now - int(last_edit_time.get(id, -1000)) < 45:
		return
	last_edit_time[id] = now
	if _apply_edit(cell, block_id):
		_record_edit(cell, block_id)


func _record_edit(cell: Vector3i, block_id: int) -> void:
	if edits.size() >= MAX_EDITS and not edits.has(cell):
		edits.erase(edits.keys()[0])
	edits[cell] = block_id
	for id in positions:
		_edit_batch.rpc_id(id, epoch, {cell: block_id})


@rpc("authority", "call_remote", "reliable")
func _edit_batch(world_epoch: int, batch: Dictionary) -> void:
	if world_epoch == epoch:
		pending_edits.merge(batch, true)


func _flush_edits() -> void:
	var applied := 0
	for cell in pending_edits.keys():
		if applied >= 32:
			break
		if _apply_edit(cell, pending_edits[cell]):
			pending_edits.erase(cell)
			applied += 1


func _apply_edit(cell: Vector3i, block_id: int) -> bool:
	var point := Vector3(cell)
	if not block_types.has(block_id) or not world.is_position_loaded(point):
		return false
	var current: Resource = world.get_block_type_at(point)
	if current == null:
		return false
	if current.id == block_id:
		return true
	applying_edit = true
	if block_id == 0:
		world.break_block_at(point, false, false)
	elif not current.unbreakable:
		world.place_block_at(point, block_types[block_id], false, false)
	applying_edit = false
	return world.get_block_type_at(point).id == block_id
