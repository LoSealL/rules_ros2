#include <iostream>
#include <memory>

#include "custom_msgs_ext/msg/fleet_status.hpp"
#include "rclcpp/rclcpp.hpp"

int main(int argc, char* argv[]) {
  rclcpp::init(argc, argv);

  auto node = std::make_shared<rclcpp::Node>("custom_msgs_ext_test_node");
  auto pub = node->create_publisher<custom_msgs_ext::msg::FleetStatus>("fleet_status", 10);

  custom_msgs_ext::msg::FleetStatus fleet;
  custom_msgs::msg::RobotStatus r;
  r.robot_name = "looper-01";
  r.online = true;
  fleet.robots.push_back(r);
  fleet.active_count = 1;

  pub->publish(fleet);
  rclcpp::shutdown();

  std::cout << "rules_ros2 cross-target IDL (custom_msgs_ext -> custom_msgs) test passed!" << std::endl;
  return 0;
}
