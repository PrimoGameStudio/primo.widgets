cmake_minimum_required(VERSION 3.16)
project(primo_terminal LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)

find_package(Qt6 REQUIRED COMPONENTS Core Gui Qml Quick)

# Vendored libghostty-vt
set(LIBGHOSTTY_VT_DIR ${CMAKE_CURRENT_SOURCE_DIR}/vendor)
include_directories(${LIBGHOSTTY_VT_DIR}/include)

qt_add_qml_module(primo_terminal
  URI Primo.Terminal
  VERSION 1.0
  OUTPUT_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}/qml/Primo/Terminal
  DEPENDENCIES QtQuick
  SOURCES
    src/terminalitem.h
    src/terminalitem.cpp
)

target_include_directories(primo_terminal PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src)
target_link_libraries(primo_terminal PRIVATE
  Qt6::Core
  Qt6::Gui
  Qt6::Qml
  Qt6::Quick
  ${LIBGHOSTTY_VT_DIR}/libghostty-vt.a
)

# Link pthread for forkpty
find_package(Threads REQUIRED)
target_link_libraries(primo_terminal PRIVATE Threads::Threads)
