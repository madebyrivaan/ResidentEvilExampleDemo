## Drives LeonCharacter's AnimationTree for its 5 animations:
## SK/idle, SK/walking, SK/running, SK/jumping, SK/falling.
extends Node

@onready var animation_tree: AnimationTree = $"../AnimationTree"
@onready var player: CharacterBody3D = $".."

@export var blend_speed: float = 10.0
@export var speed_scale_blend_speed: float = 8.0
## Playback speed multiplier applied to the running animation when sprinting.
@export_range(1.0, 2.5, 0.05) var sprint_anim_speed: float = 1.3


func _process(delta: float) -> void:
	if player == null or animation_tree == null:
		return

	var target_blend: float = 0.0
	if not player.frozen and player.input_strength > 0.01:
		if player.is_walking:
			target_blend = 1.0 * player.input_strength
		else:
			target_blend = 2.0 * player.input_strength

	var current_blend: float = animation_tree.get("parameters/Locomotion/LocomotionBlend/blend_position")
	var smooth_blend: float = lerpf(current_blend, target_blend, clampf(delta * blend_speed, 0.0, 1.0))
	animation_tree.set("parameters/Locomotion/LocomotionBlend/blend_position", smooth_blend)

	var target_scale: float = sprint_anim_speed if player.is_sprinting else 1.0
	var current_scale: float = animation_tree.get("parameters/Locomotion/TimeScale/scale")
	var smooth_scale: float = lerpf(current_scale, target_scale, clampf(delta * speed_scale_blend_speed, 0.0, 1.0))
	animation_tree.set("parameters/Locomotion/TimeScale/scale", smooth_scale)
