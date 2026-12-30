
// Upstream idevice-ffi no longer exports `idevice_to_stream`; the vendored
// idevice.h declares it and the classic ATC TLS path links it. This snippet is
// appended to ffi/src/lib.rs by the CI build: it wraps the Idevice's socket in
// a ReadWriteOpaque stream (consumes the IdeviceHandle, like upstream did).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn idevice_to_stream(
    idevice: *mut IdeviceHandle,
    stream: *mut *mut ReadWriteOpaque,
) -> *mut IdeviceFfiError {
    if idevice.is_null() || stream.is_null() {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let dev = unsafe { Box::from_raw(idevice) };
    match dev.0.get_socket() {
        Some(sock) => {
            let boxed = Box::new(ReadWriteOpaque { inner: Some(sock) });
            unsafe { *stream = Box::into_raw(boxed) };
            null_mut()
        }
        None => ffi_err!(IdeviceError::FfiInvalidArg),
    }
}
