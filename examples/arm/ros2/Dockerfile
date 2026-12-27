# ROS 2 Jazzy for the arm: rmw_zenoh, robot_state_publisher, MoveIt and RViz.
# ../sim.sh start --plan or --rviz builds and runs it (README.md, "ROS 2,
# MoveIt and RViz"). The launch file, the configurations and the maker's
# files are mounted at run time, not copied in.
FROM ros:jazzy-ros-base
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ros-jazzy-rmw-zenoh-cpp ros-jazzy-robot-state-publisher ros-jazzy-rviz2 ros-jazzy-rviz-default-plugins \
      libgl1-mesa-dri libglx-mesa0 libegl-mesa0 \
 && rm -rf /var/lib/apt/lists/*
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ros-jazzy-moveit-ros-move-group ros-jazzy-moveit-planners-ompl ros-jazzy-moveit-kinematics \
 && rm -rf /var/lib/apt/lists/*
ENV RMW_IMPLEMENTATION=rmw_zenoh_cpp
