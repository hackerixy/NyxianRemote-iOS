include("${CMAKE_CURRENT_LIST_DIR}/darwin.cmake")

# iOS does not expose these optional POSIX/GNU functions.
set(LIBCHIAKING_HAVE_ACCEPT4 OFF)
set(LIBCHIAKING_HAVE_EXPLICIT_BZERO OFF)

