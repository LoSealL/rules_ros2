#include <cmath>
#include <iostream>
#include <memory>

#include "examples/cpp_node/talker_lib.hpp"
#include "rclcpp/rclcpp.hpp"

int main(int argc, char* argv[]) {
  rclcpp::init(argc, argv);

  auto node = std::make_shared<rules_ros2_example::TalkerNode>("rules_ros2_test_node");
  if (std::string(node->get_name()) != "rules_ros2_test_node") {
    std::cerr << "Unexpected node name: " << node->get_name() << std::endl;
    rclcpp::shutdown();
    return 1;
  }

  auto status = node->make_status_msg("ok");
  if (status.data != "ok") {
    std::cerr << "Unexpected status message: " << status.data << std::endl;
    rclcpp::shutdown();
    return 1;
  }

  auto twist = node->make_twist_msg(0.5, -0.25);
  if (std::abs(twist.linear.x - 0.5) > 1e-9 || std::abs(twist.angular.z - (-0.25)) > 1e-9) {
    std::cerr << "Unexpected twist values" << std::endl;
    rclcpp::shutdown();
    return 1;
  }

  node->publish_once("test_ok", 0.5, -0.25);
  rclcpp::shutdown();
  std::cout << "rules_ros2 C++ runtime test passed!" << std::endl;
  return 0;
}
