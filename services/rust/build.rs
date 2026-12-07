/// main genera en OUT_DIR el código gRPC y pide repetirlo si cambia el contrato
fn main() -> Result<(), Box<dyn std::error::Error>> {
    println!("cargo::rerun-if-changed=../../proto/evento.proto");
    tonic_prost_build::compile_protos("../../proto/evento.proto")?;
    Ok(())
}
