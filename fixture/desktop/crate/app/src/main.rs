//! A stand-in desktop app: its manifest carries `[package.metadata.np.desktop]`,
//! and it needs no window toolkit, so the fixture builds anywhere.

fn main() {
    println!("{}", library::greeting("app"));
}
