// swift-tools-version: 5.9
import PackageDescription

// libjpeg-turbo 3.2.1 JPEG_SOURCES from CMakeLists.txt, plus arithmetic coding.
// Other .c files here are included by the per-precision wrappers; don't compile them twice.
let jpegSources = [
    "jaricom.c", "jcapimin.c", "jcarith.c",
    "jchuff.c", "jcicc.c", "jcinit.c",
    "jclhuff.c", "jcmarker.c", "jcmaster.c",
    "jcomapi.c", "jcparam.c", "jcphuff.c",
    "jctrans.c", "jdapimin.c", "jdarith.c",
    "jdatadst.c", "jdatasrc.c", "jdhuff.c",
    "jdicc.c", "jdinput.c", "jdlhuff.c",
    "jdmarker.c", "jdmaster.c", "jdphuff.c",
    "jdtrans.c", "jerror.c", "jfdctflt.c",
    "jmemmgr.c", "jmemnobs.c", "jpeg_nbits.c",
    "wrapper/jcapistd-12.c", "wrapper/jcapistd-16.c", "wrapper/jcapistd-8.c",
    "wrapper/jccoefct-12.c", "wrapper/jccoefct-8.c", "wrapper/jccolor-12.c",
    "wrapper/jccolor-16.c", "wrapper/jccolor-8.c", "wrapper/jcdctmgr-12.c",
    "wrapper/jcdctmgr-8.c", "wrapper/jcdiffct-12.c", "wrapper/jcdiffct-16.c",
    "wrapper/jcdiffct-8.c", "wrapper/jclossls-12.c", "wrapper/jclossls-16.c",
    "wrapper/jclossls-8.c", "wrapper/jcmainct-12.c", "wrapper/jcmainct-16.c",
    "wrapper/jcmainct-8.c", "wrapper/jcprepct-12.c", "wrapper/jcprepct-16.c",
    "wrapper/jcprepct-8.c", "wrapper/jcsample-12.c", "wrapper/jcsample-16.c",
    "wrapper/jcsample-8.c", "wrapper/jdapistd-12.c", "wrapper/jdapistd-16.c",
    "wrapper/jdapistd-8.c", "wrapper/jdcoefct-12.c", "wrapper/jdcoefct-8.c",
    "wrapper/jdcolor-12.c", "wrapper/jdcolor-16.c", "wrapper/jdcolor-8.c",
    "wrapper/jddctmgr-12.c", "wrapper/jddctmgr-8.c", "wrapper/jddiffct-12.c",
    "wrapper/jddiffct-16.c", "wrapper/jddiffct-8.c", "wrapper/jdlossls-12.c",
    "wrapper/jdlossls-16.c", "wrapper/jdlossls-8.c", "wrapper/jdmainct-12.c",
    "wrapper/jdmainct-16.c", "wrapper/jdmainct-8.c", "wrapper/jdmerge-12.c",
    "wrapper/jdmerge-8.c", "wrapper/jdpostct-12.c", "wrapper/jdpostct-16.c",
    "wrapper/jdpostct-8.c", "wrapper/jdsample-12.c", "wrapper/jdsample-16.c",
    "wrapper/jdsample-8.c", "wrapper/jfdctfst-12.c", "wrapper/jfdctfst-8.c",
    "wrapper/jfdctint-12.c", "wrapper/jfdctint-8.c", "wrapper/jidctflt-12.c",
    "wrapper/jidctflt-8.c", "wrapper/jidctfst-12.c", "wrapper/jidctfst-8.c",
    "wrapper/jidctint-12.c", "wrapper/jidctint-8.c", "wrapper/jidctred-12.c",
    "wrapper/jidctred-8.c", "wrapper/jquant1-12.c", "wrapper/jquant1-8.c",
    "wrapper/jquant2-12.c", "wrapper/jquant2-8.c", "wrapper/jutils-12.c",
    "wrapper/jutils-16.c", "wrapper/jutils-8.c",
].map { "LibJPEG/" + $0 }

let package = Package(
    name: "DjVuCodec",
    platforms: [.macOS("15.0")],
    products: [.library(name: "CDjVuCodec", type: .static, targets: ["CDjVuCodec"])],
    targets: [
        .target(
            name: "CDjVuCodec",
            sources: ["DjVuCodec.cpp", "DjVuLibre"] + jpegSources,
            publicHeadersPath: "include",
            cSettings: [.headerSearchPath("LibJPEG")],
            cxxSettings: [
                .headerSearchPath("LibJPEG"),
                .define("HAVE_CONFIG_H"),
                .define("NDEBUG"),
                .define("DIR_DATADIR", to: "\"/usr/share\""),
            ],
            linkerSettings: [.linkedFramework("CoreFoundation")]
        ),
    ],
    cxxLanguageStandard: .cxx14
)
