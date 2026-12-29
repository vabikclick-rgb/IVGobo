export * from 'troika-three-text/core';

const failed = new WeakMap();

// Troika's callback runs only when a layout is needed. Repeated frames and
// updates that arrive during an earlier sync must both settle their promises.
export function syncText(mesh) {
    return new Promise((resolve, reject) => {
        if (!mesh || typeof mesh.sync !== 'function') throw Error('Expected a Troika Text mesh');
        const done = error => {
            if (error) {
                failed.set(mesh, error);
                reject(error);
            } else {
                failed.delete(mesh);
                resolve(mesh);
            }
        };
        if (mesh._needsSync) {
            mesh.sync(done);
        } else if (mesh._isSyncing) {
            const settle = event => {
                mesh.removeEventListener('synccomplete', settle);
                mesh.removeEventListener('syncerror', settle);
                done(event.error);
            };
            mesh.addEventListener('synccomplete', settle);
            mesh.addEventListener('syncerror', settle);
        } else if (failed.has(mesh)) {
            reject(failed.get(mesh));
        } else {
            resolve(mesh);
        }
    });
}
