#pragma once

#include <memory>
#include <string>

#include "geometry_msgs/msg/twist.hpp"
#include "rclcpp/rclcpp.hpp"
#include "std_msgs/msg/string.hpp"

namespace rules_ros2_example {

class TalkerNode : public rclcpp::Node {
 public:
  explicit TalkerNode(const std::string& node_name = "rules_ros2_talker");

  std_msgs::msg::String make_status_msg(const std::string& text) const;
  geometry_msgs::msg::Twist make_twist_msg(double linear_x, double angular_z) const;
  void publish_once(const std::string& text, double linear_x, double angular_z);

 private:
  rclcpp::Publisher<std_msgs::msg::String>::SharedPtr status_pub_;
  rclcpp::Publisher<geometry_msgs::msg::Twist>::SharedPtr cmd_vel_pub_;
};

}  // namespace rules_ros2_example
