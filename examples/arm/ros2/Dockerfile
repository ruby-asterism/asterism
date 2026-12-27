# ROS 2 Jazzy that shows the arm: rmw_zenoh, robot_state_publisher and RViz.
# ../sim.sh start --rviz builds and runs it (README.md, "ROS 2 and RViz").
# The launch file, RViz's configuration and the maker's files are mounted at
# run time, not copied in.
FROM ros:jazzy-ros-base
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ros-jazzy-rmw-zenoh-cpp ros-jazzy-robot-state-publisher ros-jazzy-rviz2 ros-jazzy-rviz-default-plugins \
      libgl1-mesa-dri libglx-mesa0 libegl-mesa0 \
 && rm -rf /var/lib/apt/lists/*
ENV RMW_IMPLEMENTATION=rmw_zenoh_cpp
