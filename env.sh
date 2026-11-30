# Build environment. Source it before building:  . ./env.sh
# The defaults are where Homebrew puts things on an Apple-silicon Mac; set any
# of these variables beforehand to use your own locations.
export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@21}"
export ANDROID_HOME="${ANDROID_HOME:-/opt/homebrew/share/android-commandlinetools}"
export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-$ANDROID_HOME/ndk/27.2.12479018}"
export PATH="$JAVA_HOME/bin:$HOME/go/bin:$ANDROID_HOME/platform-tools:$PATH"
