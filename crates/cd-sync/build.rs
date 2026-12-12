fn main() {
    println!("cargo:rerun-if-changed=native/pad.m");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos") {
        cc::Build::new()
            .file("native/pad.m")
            .flag("-fobjc-arc")
            .compile("crossdevice_pad");
        println!("cargo:rustc-link-lib=framework=AppKit");
        println!("cargo:rustc-link-lib=framework=Foundation");
    }
}
