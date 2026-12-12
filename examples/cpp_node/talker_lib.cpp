#include "examples/cpp_node/talker_lib.hpp"

namespace rules_ros2_example {

TalkerNode::TalkerNode(const std::string& node_name) : rclcpp::Node(node_name) {
  status_pub_ = this->create_publisher<std_msgs::msg::String>("status", 10);
  cmd_vel_pub_ = this->create_publisher<geometry_msgs::msg::Twist>("cmd_vel", 10);
}

std_msgs::msg::String TalkerNode::make_status_msg(const std::string& text) const {
  std_msgs::msg::String msg;
  msg.data = text;
  return msg;
}

geometry_msgs::msg::Twist TalkerNode::make_twist_msg(double linear_x, double angular_z) const {
  geometry_msgs::msg::Twist msg;
  msg.linear.x = linear_x;
  msg.angular.z = angular_z;
  return msg;
}

void TalkerNode::publish_once(const std::string& text, double linear_x, double angular_z) {
  status_pub_->publish(make_status_msg(text));
  cmd_vel_pub_->publish(make_twist_msg(linear_x, angular_z));
}

}  // namespace rules_ros2_example
