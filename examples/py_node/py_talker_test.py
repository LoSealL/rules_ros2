import sys
import rclpy
from rclpy.node import Node
from geometry_msgs.msg import Twist
from std_msgs.msg import String
from examples.py_node.py_helper import make_greeting


def main() -> int:
    assert make_greeting() == "hello from transitive ros2_py_library"
    rclpy.init()
    node = Node("rules_ros2_py_test_node")
    assert node.get_name() == "rules_ros2_py_test_node"

    pub_str = node.create_publisher(String, "py_test_status", 10)
    pub_cmd = node.create_publisher(Twist, "py_test_cmd_vel", 10)

    s = String(data="ok")
    t = Twist()
    t.linear.x = 0.3
    pub_str.publish(s)
    pub_cmd.publish(t)

    node.destroy_node()
    rclpy.shutdown()
    print("rules_ros2 Python (rclpy) runtime test passed!")
    return 0


if __name__ == "__main__":
    sys.exit(main())
