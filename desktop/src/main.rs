fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.iter().any(|a| a == "--version" || a == "-V") {
        println!("Nactopus Installer {}", nactopus_installer::version::VERSION);
        return;
    }
    if args.iter().any(|a| a == "--help" || a == "-h") {
        println!("Nactopus Installer {v}\nInstalls manager {v} on NAC firmware {f} over existing authorized root SSH.\nUsage: nactopus-installer [--version]\nNo account, telemetry, background discovery, remote service or automatic reboot.", v = nactopus_installer::version::VERSION, f = nactopus_installer::version::FIRMWARE);
        return;
    }
    nactopus_installer::ui::run_gui();
}
