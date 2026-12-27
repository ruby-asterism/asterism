# What ROS 2 shows of the arm: robot_state_publisher turns /joint_states
# (from ../ros.rb) into tf with the maker's URDF, RViz draws it.
#
#   ros2 launch /arm/arm.launch.py [rviz:=false]
#
# /maker is the maker's package mycobot_description (../fetch.rb).
from launch import LaunchDescription
from launch.actions import DeclareLaunchArgument, Shutdown
from launch.conditions import IfCondition
from launch.substitutions import LaunchConfiguration
from launch_ros.actions import Node

URDF = "/maker/urdf/mycobot_280_jn/mycobot_280_jn_adaptive_gripper_parallel.urdf"
# The point between the fingertips, which the URDF does not have: TOOL of
# ../lib/kinematics.rb, in the gripper's frame.
TOOL = "--x -0.0006 --y 0.071 --z -0.0082 --frame-id gripper_base --child-frame-id tool"


def generate_launch_description():
    with open(URDF) as f:
        urdf = f.read().replace("package://mycobot_description/", "file:///maker/")
    # publish_frequency is the most it publishes; well over the 50 states a second, or it leaves some out
    return LaunchDescription([
        DeclareLaunchArgument("rviz", default_value="true"),
        Node(package="robot_state_publisher", executable="robot_state_publisher",
             parameters=[{"robot_description": urdf, "publish_frequency": 200.0}]),
        Node(package="tf2_ros", executable="static_transform_publisher", arguments=TOOL.split()),
        Node(package="rviz2", executable="rviz2", arguments=["-d", "/arm/arm.rviz"],
             condition=IfCondition(LaunchConfiguration("rviz")), on_exit=Shutdown()),
    ])
