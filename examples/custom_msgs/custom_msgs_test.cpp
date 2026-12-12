#include <cmath>
#include <iostream>
#include <memory>
#include <string>

#include "custom_msgs/action/move_base.h"
#include "custom_msgs/action/move_base.hpp"
#include "custom_msgs/msg/robot_status.h"
#include "custom_msgs/msg/robot_status.hpp"
#include "custom_msgs/srv/set_speed.hpp"
#include "rclcpp/rclcpp.hpp"
#include "rclcpp_action/rclcpp_action.hpp"
#include "rosidl_typesupport_fastrtps_c/identifier.h"
#include "rosidl_typesupport_fastrtps_cpp/identifier.hpp"
#include "rosidl_typesupport_introspection_c/identifier.h"
#include "rosidl_typesupport_introspection_cpp/identifier.hpp"

int main(int argc, char* argv[]) {
  rclcpp::init(argc, argv);

  auto node = std::make_shared<rclcpp::Node>("custom_msgs_test_node");
  auto pub = node->create_publisher<custom_msgs::msg::RobotStatus>("robot_status", 10);

  auto srv = node->create_service<custom_msgs::srv::SetSpeed>(
      "set_speed",
      [](const std::shared_ptr<custom_msgs::srv::SetSpeed::Request> req,
         std::shared_ptr<custom_msgs::srv::SetSpeed::Response> res) {
        res->accepted = std::abs(req->linear_x) <= 2.0;
        res->message = res->accepted ? "ok" : "too fast";
      });
  (void)srv;

  custom_msgs::msg::RobotStatus msg;
  msg.header.frame_id = "base_link";
  msg.robot_name = "looper";
  msg.battery_voltage = 24.5;
  msg.online = true;

  if (msg.header.frame_id != "base_link" || msg.robot_name != "looper" || !msg.online) {
    std::cerr << "Unexpected RobotStatus fields" << std::endl;
    rclcpp::shutdown();
    return 1;
  }

  pub->publish(msg);

  // Verify both FastRTPS and Introspection dispatch for C and C++ typesupport.
  auto cpp_msg_ts =
      rosidl_typesupport_cpp::get_message_type_support_handle<custom_msgs::msg::RobotStatus>();
  auto c_msg_ts = ROSIDL_GET_MSG_TYPE_SUPPORT(custom_msgs, msg, RobotStatus);
  if (!cpp_msg_ts || !c_msg_ts ||
      !get_message_typesupport_handle(
          cpp_msg_ts, rosidl_typesupport_fastrtps_cpp::typesupport_identifier) ||
      !get_message_typesupport_handle(
          cpp_msg_ts, rosidl_typesupport_introspection_cpp::typesupport_identifier) ||
      !get_message_typesupport_handle(c_msg_ts, rosidl_typesupport_fastrtps_c__identifier) ||
      !get_message_typesupport_handle(c_msg_ts, rosidl_typesupport_introspection_c__identifier)) {
    std::cerr << "Failed to resolve C/C++ typesupport handles for RobotStatus" << std::endl;
    rclcpp::shutdown();
    return 1;
  }

  custom_msgs::action::MoveBase::Goal goal;
  goal.target_x = 1.5;
  goal.target_y = -0.5;
  auto action_ts =
      rosidl_typesupport_cpp::get_action_type_support_handle<custom_msgs::action::MoveBase>();
  auto c_action_ts = ROSIDL_GET_ACTION_TYPE_SUPPORT(custom_msgs, MoveBase);
  if (!action_ts || !action_ts->goal_service_type_support ||
      !action_ts->result_service_type_support || !action_ts->cancel_service_type_support ||
      !action_ts->feedback_message_type_support || !action_ts->status_message_type_support ||
      !c_action_ts || !c_action_ts->goal_service_type_support ||
      !c_action_ts->result_service_type_support || !c_action_ts->cancel_service_type_support ||
      !c_action_ts->feedback_message_type_support || !c_action_ts->status_message_type_support ||
      std::abs(goal.target_x - 1.5) > 1e-9) {
    std::cerr << "Unexpected MoveBase action type support or goal" << std::endl;
    rclcpp::shutdown();
    return 1;
  }

  auto action_client =
      rclcpp_action::create_client<custom_msgs::action::MoveBase>(node, "move_base");
  if (!action_client) {
    std::cerr << "Failed to create MoveBase rclcpp_action client" << std::endl;
    rclcpp::shutdown();
    return 1;
  }

  rclcpp::shutdown();

  std::cout << "rules_ros2 custom_msgs (.msg + .srv + .action) IDL runtime test passed!" << std::endl;
  return 0;
}
