#include <iostream>
#include <memory>

#include "examples/cpp_node/talker_lib.hpp"
#include "nav_msgs/msg/odometry.hpp"
#include "rclcpp/rclcpp.hpp"

int main(int argc, char* argv[]) {
  rclcpp::init(argc, argv);
  auto node = std::make_shared<rules_ros2_example::TalkerNode>("rules_ros2_talker");
  node->publish_once("hello from rules_ros2", 0.2, 0.0);

  nav_msgs::msg::Odometry odom;
  odom.header.frame_id = "odom";
  std::cout << "Published message from node: " << node->get_name()
            << " (odom frame=" << odom.header.frame_id << ")" << std::endl;

  rclcpp::shutdown();
  return 0;
}
