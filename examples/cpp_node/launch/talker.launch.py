import os
from ament_index_python.packages import get_package_share_directory
from launch import LaunchDescription
from launch.actions import LogInfo
from launch_ros.actions import Node


def generate_launch_description():
    share_dir = get_package_share_directory("cpp_node_pkg")
    exe = "talker_node.exe" if os.name == "nt" else "talker_node"
    return LaunchDescription([
        LogInfo(msg=f"Resolved cpp_node_pkg share_dir: {share_dir}"),
        Node(
            package="cpp_node_pkg",
            executable=exe,
            output="screen",
        ),
    ])
