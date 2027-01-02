//! RouteSim's addition to idevice-ffi: the CoreDevice location service (iOS 27+).
//!
//! The DVT location service only takes latitude and longitude, so iOS hands apps a location
//! without a speed (-1). This service also plays a short route at a given speed, and then
//! iOS reports that speed and the direction of travel to every app.
//!
//! scripts/build-idevice.sh copies this file into the ffi crate.

use std::{borrow::Cow, ptr::null_mut, time::Duration};

use idevice::{IdeviceError, ReadWrite, RsdService, core_device::CoreDeviceServiceClient};

use crate::{
    IdeviceFfiError, core_device_proxy::AdapterHandle, ffi_err, rsd::RsdHandshakeHandle,
    run_sync_local,
};

const FEATURE: &str = "com.apple.coredevice.feature.simulatelocation";
const SET: &str = "com.apple.coredevice.action.setsimulatedlocation";
const ROUTE: &str = "com.apple.coredevice.action.startlocationsimulation";
const CLEAR: &str = "com.apple.coredevice.action.clearsimulatedlocation";

struct LocationService(CoreDeviceServiceClient<Box<dyn ReadWrite>>);

impl RsdService for LocationService {
    fn rsd_service_name() -> Cow<'static, str> {
        Cow::Borrowed("com.apple.coredevice.locationservice")
    }

    async fn from_stream(stream: Box<dyn ReadWrite>) -> Result<Self, IdeviceError> {
        Ok(Self(CoreDeviceServiceClient::new(stream).await?))
    }
}

fn point(latitude: f64, longitude: f64) -> plist::Dictionary {
    let mut d = plist::Dictionary::new();
    d.insert("latitude".into(), plist::Value::Real(latitude));
    d.insert("longitude".into(), plist::Value::Real(longitude));
    d
}

/// `coordinates` holds latitude, longitude, latitude, longitude, ...
/// `step` is the distance in metres between two location updates.
fn route_input(coordinates: &[f64], speed: f64, step: f64) -> plist::Dictionary {
    let waypoints = coordinates
        .chunks_exact(2)
        .map(|c| plist::Value::Dictionary(point(c[0], c[1])))
        .collect();
    let mut distance = plist::Dictionary::new();
    distance.insert("_0".into(), plist::Value::Real(step));
    let mut pacing = plist::Dictionary::new();
    pacing.insert("distance".into(), plist::Value::Dictionary(distance));

    let mut input = plist::Dictionary::new();
    input.insert("waypoints".into(), plist::Value::Array(waypoints));
    input.insert("speed".into(), plist::Value::Real(speed));
    input.insert("pacing".into(), plist::Value::Dictionary(pacing));
    input
}

/// One request on a connection of its own. Now and then the device acknowledges a request
/// without ever sending the result, so every try is bounded and there may be a second one.
fn invoke(
    adapter: *mut AdapterHandle,
    handshake: *mut RsdHandshakeHandle,
    action: &'static str,
    input: plist::Dictionary,
    timeout_ms: u64,
    tries: usize,
) -> *mut IdeviceFfiError {
    let res: Result<(), IdeviceError> = run_sync_local(async move {
        let adapter = unsafe { &mut (*adapter).0 };
        let handshake = unsafe { &mut (*handshake).0 };
        let mut last = IdeviceError::Timeout;
        for _ in 0..tries {
            let call = async {
                let mut service = LocationService::connect_rsd(adapter, handshake).await?;
                service
                    .0
                    .invoke_with_plist_action(FEATURE, input.clone(), action)
                    .await
                    .map(|_| ())
            };
            match tokio::time::timeout(Duration::from_millis(timeout_ms), call).await {
                Ok(Ok(())) => return Ok(()),
                Ok(Err(e)) => last = e,
                Err(_) => last = IdeviceError::Timeout,
            }
        }
        Err(last)
    });
    match res {
        Ok(()) => null_mut(),
        Err(e) => ffi_err!(e),
    }
}

/// Moves the device along `count` points at `speed` m/s; it stays at the last one.
/// A single point is set as a fixed location (without a speed).
///
/// # Safety
/// `adapter` and `handshake` must be valid handles of this library; `coordinates` must point
/// to 2 * `count` doubles (latitude, longitude, ...).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rs_motion_play(
    adapter: *mut AdapterHandle,
    handshake: *mut RsdHandshakeHandle,
    coordinates: *const f64,
    count: usize,
    speed: f64,
    step: f64,
    timeout_ms: u64,
) -> *mut IdeviceFfiError {
    if adapter.is_null() || handshake.is_null() || coordinates.is_null() || count == 0 {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let coordinates = unsafe { std::slice::from_raw_parts(coordinates, count * 2) };
    if count == 1 {
        let input = point(coordinates[0], coordinates[1]);
        return invoke(adapter, handshake, SET, input, timeout_ms, 2);
    }
    if !(speed.is_finite() && speed > 0.0 && step.is_finite() && step > 0.0) {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let input = route_input(coordinates, speed, step);
    // A second try would start where the device was seconds ago; the caller sends a new piece.
    invoke(adapter, handshake, ROUTE, input, timeout_ms, 1)
}

/// Ends the simulation of this service; the real location comes back.
///
/// # Safety
/// `adapter` and `handshake` must be valid handles of this library.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rs_motion_clear(
    adapter: *mut AdapterHandle,
    handshake: *mut RsdHandshakeHandle,
    timeout_ms: u64,
) -> *mut IdeviceFfiError {
    if adapter.is_null() || handshake.is_null() {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    invoke(adapter, handshake, CLEAR, plist::Dictionary::new(), timeout_ms, 2)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn route_has_the_shape_the_device_decodes() {
        let input = route_input(&[52.5, 13.4, 52.6, 13.5], 25.0, 12.5);
        let points = input["waypoints"].as_array().unwrap();
        assert_eq!(points.len(), 2);
        let last = points[1].as_dictionary().unwrap();
        assert_eq!(last["latitude"].as_real(), Some(52.6));
        assert_eq!(last["longitude"].as_real(), Some(13.5));
        assert_eq!(input["speed"].as_real(), Some(25.0));
        let distance = input["pacing"].as_dictionary().unwrap()["distance"].as_dictionary().unwrap();
        assert_eq!(distance["_0"].as_real(), Some(12.5));
    }
}
