import rclpy
from rclpy.node import Node
from std_msgs.msg import String


def main():
    rclpy.init()
    node = Node("rules_ros2_py_talker")
    pub = node.create_publisher(String, "py_status", 10)
    msg = String()
    msg.data = "hello from rules_ros2 rclpy"
    pub.publish(msg)
    print(f"Published from Python node: {node.get_name()} -> {msg.data}")
    node.destroy_node()
    rclpy.shutdown()


if __name__ == "__main__":
    main()
