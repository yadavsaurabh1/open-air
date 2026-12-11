package hev.htproxy

// JNI entry points of libhev-socks5-tunnel.so (src/hev-jni.c). It registers all four on
// hev/htproxy/TProxyService when loaded, so every one must exist here with the same types.
object TProxyService {
    init {
        System.loadLibrary("hev-socks5-tunnel")
    }

    @JvmStatic external fun TProxyStartService(configPath: String, fd: Int): Boolean

    @JvmStatic external fun TProxyStopService(): Boolean

    @JvmStatic external fun TProxyIsRunning(): Boolean

    @JvmStatic external fun TProxyGetStats(): LongArray
}
