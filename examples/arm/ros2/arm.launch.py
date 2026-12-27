# What ROS 2 does for the arm: robot_state_publisher turns /joint_states
# (from ../ros.rb) into tf with the maker's URDF, MoveIt's move_group finds
# ways when ../ros.rb asks for one, RViz draws. Nothing here moves the arm:
# move_group is not allowed to execute anything.
#
#   ros2 launch /arm/arm.launch.py [rviz:=false]
#
# /maker is the maker's package mycobot_description (../fetch.rb), /model
# is ../model.
import math
import xml.etree.ElementTree as ET

from launch import LaunchDescription
from launch.actions import DeclareLaunchArgument, Shutdown
from launch.conditions import IfCondition
from launch.substitutions import LaunchConfiguration
from launch_ros.actions import Node

URDF = "/maker/urdf/mycobot_280_jn/mycobot_280_jn_adaptive_gripper_parallel.urdf"
# The point between the fingertips, which the URDF does not have: TOOL of
# ../lib/kinematics.rb, in the gripper's frame.
TOOL = {"link": "tool", "parent": "gripper_base", "xyz": "-0.0006 0.071 -0.0082"}
# The bodies of ../model/arm.xml and the links of the URDF that they are.
LINKS = {"base": "joint1", "link1": "joint2", "link2": "joint3", "link3": "joint4", "link4": "joint5",
         "link5": "joint6", "gripper": "gripper_base", "left1": "gripper_left1", "left2": "gripper_left2",
         "left3": "gripper_left3", "right1": "gripper_right1", "right2": "gripper_right2", "right3": "gripper_right3"}
# The rehearsal wants 5 mm between two shapes and moves the joints a little to
# both sides, so MoveIt keeps farther away: each shape of the arm is larger by
# GROWN on every side, and things are kept off by PADDING more.
GROWN = 0.003
PADDING = 0.005
SPEED = math.radians(160)  # rad/s, FULL_SPEED of ../lib/arm_body.rb


def shapes():
    """Each link's collision shapes as MuJoCo has them: [(kind, size, pos, turn about z)]."""
    found = {}
    pad = None
    for default in ET.parse("/model/arm.xml").iter("default"):
        if default.get("class") == "pad":
            pad = default.find("geom").get("size")

    def look(body):
        for geom in body.findall("geom"):
            if geom.get("class") != "visual":
                size = [float(x) for x in geom.get("size", pad).split()]
                pos = geom.get("pos", "0 0 0")
                turn = float(geom.get("euler", "0 0 0").split()[2])
                found.setdefault(LINKS[body.get("name")], []).append((geom.get("type", "box"), size, pos, turn))
        for child in body.findall("body"):
            look(child)

    look(ET.parse("/model/arm.xml").find("worldbody/body"))
    return found


def urdf():
    """The maker's URDF with the point tool, and MuJoCo's shapes in place of the meshes to look for collisions."""
    with open(URDF) as f:
        robot = ET.fromstring(f.read().replace("package://mycobot_description/", "file:///maker/"))
    known = shapes()
    for link in robot.findall("link"):
        for mesh in link.findall("collision"):
            link.remove(mesh)
        for kind, size, pos, turn in known.get(link.get("name"), []):
            shape = ET.SubElement(link, "collision")
            ET.SubElement(shape, "origin", xyz=pos, rpy="0 0 %f" % math.radians(turn))
            geometry = ET.SubElement(shape, "geometry")
            if kind == "cylinder":
                ET.SubElement(geometry, "cylinder", radius=str(size[0] + GROWN), length=str(2 * (size[1] + GROWN)))
            else:
                ET.SubElement(geometry, "box", size=" ".join(str(2 * (x + GROWN)) for x in size))
    ET.SubElement(robot, "link", name=TOOL["link"])
    joint = ET.SubElement(robot, "joint", name="tool_joint", type="fixed")
    ET.SubElement(joint, "parent", link=TOOL["parent"])
    ET.SubElement(joint, "child", link=TOOL["link"])
    ET.SubElement(joint, "origin", xyz=TOOL["xyz"], rpy="0 0 0")
    return ET.tostring(robot, encoding="unicode")


def move_group(robot):
    with open("/arm/arm.srdf") as f:
        srdf = f.read()
    joints = [j.get("name") for j in ET.fromstring(robot).findall("joint") if j.get("type") == "revolute"]
    limits = {"has_velocity_limits": True, "max_velocity": SPEED, "has_acceleration_limits": True, "max_acceleration": 5.0}
    return {
        "robot_description": robot,
        "robot_description_semantic": srdf,
        "robot_description_kinematics": {"arm": {
            "kinematics_solver": "kdl_kinematics_plugin/KDLKinematicsPlugin",
            "kinematics_solver_timeout": 0.02}},
        "robot_description_planning": {
            "joint_limits": {j: limits for j in joints},
            "default_robot_padding": PADDING, "default_attached_padding": GROWN + PADDING},
        "planning_pipelines": ["ompl"],
        "ompl": {
            "planning_plugins": ["ompl_interface/OMPLPlanner"],
            # No time parameterization: who gets the way decides how fast (../lib/pace.rb).
            "request_adapters": ["default_planning_request_adapters/ValidateWorkspaceBounds",
                                 "default_planning_request_adapters/CheckStartStateBounds",
                                 "default_planning_request_adapters/CheckStartStateCollision"],
            "response_adapters": ["default_planning_response_adapters/ValidateSolution"],
            "planner_configs": {"RRTConnect": {"type": "geometric::RRTConnect", "range": 0.0}},
            "arm": {"planner_configs": ["RRTConnect"], "default_planner_config": "RRTConnect",
                    "projection_evaluator": "joints(joint2_to_joint1,joint3_to_joint2)",
                    "longest_valid_segment_fraction": 0.005}},
        "allow_trajectory_execution": False,
        "disable_capabilities": "move_group/MoveGroupExecuteTrajectoryAction move_group/MoveGroupMoveAction",
        "publish_planning_scene": False,
        "publish_geometry_updates": False,
        "publish_state_updates": False,
        "publish_transforms_updates": False,
    }


def generate_launch_description():
    robot = urdf()
    # publish_frequency is the most it publishes; well over the 50 states a second, or it leaves some out
    return LaunchDescription([
        DeclareLaunchArgument("rviz", default_value="true"),
        Node(package="robot_state_publisher", executable="robot_state_publisher",
             parameters=[{"robot_description": robot, "publish_frequency": 200.0}]),
        Node(package="moveit_ros_move_group", executable="move_group", parameters=[move_group(robot)]),
        Node(package="rviz2", executable="rviz2", arguments=["-d", "/arm/arm.rviz"],
             condition=IfCondition(LaunchConfiguration("rviz")), on_exit=Shutdown()),
    ])
