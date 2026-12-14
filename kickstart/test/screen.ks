# ONLY for scripts/boot-test.sh in screen mode (CI): render-ks.sh appends this
# when PERIHELION_KS_TEST=screen. It answers the questions that come before
# Anaconda's Installation Summary (language, keyboard, timezone) and nothing
# else, so the graphical installer stops at the summary with the real
# Perihelion kickstart behind it, and the test can look at that screen. It
# does not touch a disk. build-iso.sh still requires "boottest" in the name.
graphical
lang en_US.UTF-8
keyboard us
timezone UTC --utc
