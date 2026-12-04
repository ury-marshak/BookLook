import CDjVuCodec

enum DjVuCodec {
    static var version: String { String(cString: bl_djvu_version()) }
}
