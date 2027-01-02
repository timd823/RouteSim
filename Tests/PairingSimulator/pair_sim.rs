//! Plays the iPhone's part of "Mit diesem iPhone koppeln" for the Linux test: connects to
//! RouteSim's listener, starts pair-setup and types in the code from a file.
//! test-bridge-linux.sh builds this as an example of idevice-ffi, so it needs no crate of its own.
//!
//! pair_sim <port> <code-file> ok|wrong|quit
//!   ok    = enter the shown code, wrong = enter another one, quit = hang up at the prompt

use idevice::remote_pairing::{
    RemotePairingClient, RpPairingFile, RpPairingSocket, RpPairingSocketProvider,
};
use plist::{Dictionary, Value};
use std::time::Duration;

fn dict(key: &str, value: Value) -> Value {
    let mut d = Dictionary::new();
    d.insert(key.into(), value);
    Value::Dictionary(d)
}

async fn read_code(path: &str) -> String {
    for _ in 0..100 {
        if let Ok(s) = std::fs::read_to_string(path)
            && s.trim().len() == 6
        {
            return s.trim().to_string();
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("no code in {path}");
}

#[tokio::main]
async fn main() {
    let args: Vec<String> = std::env::args().collect();
    let (port, code_file, mode) = (&args[1], args[2].clone(), args[3].clone());
    let stream = tokio::net::TcpStream::connect(format!("127.0.0.1:{port}"))
        .await
        .expect("connect");
    let mut socket = RpPairingSocket::new(stream);

    // iOS asks for pair-setup right away, without trying pair-verify first.
    let mut hello = Dictionary::new();
    hello.insert(
        "hostOptions".into(),
        dict("attemptPairVerify", Value::Boolean(false)),
    );
    hello.insert("wireProtocolVersion".into(), Value::Integer(26.into()));
    let hello = dict(
        "request",
        dict("_0", dict("handshake", dict("_0", Value::Dictionary(hello)))),
    );
    socket.send_plain(hello, 0).await.expect("send handshake");
    let answer = socket.recv_plain().await.expect("handshake answer");
    let text = format!("{answer:?}");
    assert!(text.contains("RouteSim"), "host name missing: {text}");
    assert!(
        text.contains("\"allowsPinlessPairing\": Boolean(false)"),
        "must ask for a code: {text}"
    );

    let mut client = RemotePairingClient::new(socket, "Test-iPhone");
    let mut file = RpPairingFile::generate("Test-iPhone");
    let result = client
        .pair(&mut file, || {
            let (code_file, mode) = (code_file.clone(), mode.clone());
            async move {
                let code = read_code(&code_file).await;
                match mode.as_str() {
                    "wrong" => format!("{:06}", (code.parse::<u32>().unwrap() + 1) % 1_000_000),
                    "quit" => std::process::exit(0),
                    _ => code,
                }
            }
        })
        .await;
    match (&result, mode.as_str()) {
        (Ok(()), "ok") => {
            let peer = client.paired_peer_device().expect("peer");
            println!("   sim: paired with \"{}\" ({})", peer.name, peer.model);
            assert_eq!(peer.name, "RouteSim");
        }
        (Err(e), "wrong") => println!("   sim: rejected as expected: {e:?}"),
        _ => panic!("unexpected result in mode {mode}: {result:?}"),
    }
}
