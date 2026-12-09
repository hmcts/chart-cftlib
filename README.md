# chart-cftlib

Helm chart for running a CFT service and its platform dependencies under [rse-cft-lib](https://github.com/hmcts/rse-cft-lib) in a single Preview pod.

The pod runs the consumer's cftlib image, which starts the service with CCD, AM, XUI and the optional work allocation and hearings services in one JVM. It authenticates against the real AAT IDAM and S2S. For the `hmc` and `servicebus` features it adds the Service Bus emulator and its SQL Server as containers of the same pod.

## What the consumer provides

- **The image**, built from the service with a warm Gradle cache. The default command is `./gradlew --offline --no-daemon --console=plain bootWithCCD` in `/app`. For `hmc` the image also holds the Service Bus emulator config, written at build time with `./gradlew writeServiceBusConfig` to `build/cftlib/servicebus/Config.json` (`serviceBus.configPath`).
- **`build.gradle`** reads the heap from the variable the chart sets (its name is a value). The auth mode needs no change: the chart sets `RSE_LIB_AUTH_MODE`, which overrides `authMode`.

  ```groovy
  bootWithCCD {
      maxHeapSize = System.getenv('CFTLIB_MAX_HEAP') ?: '4g'
  }
  ```

  The same `features` and environment go to `writeServiceBusConfig`. Do not set `CI` in the image: cftlib skips the AAT secrets when it is set.
- **A ready file.** The service's `CFTLibConfigurer` writes the path in `CFTLIB_READY_FILE` once its users, role assignments and CCD definition are in place. The pod is ready, and the helm install finishes, only then.
- **The team's own key vault** (`vault`), holding copies of `aat-env` and the work allocation and hearings secrets: see [Secrets in the team vault](#secrets-in-the-team-vault).
- **A service account with workload identity** that can read the team vault and any others you list in `keyVaults`.
- **Secrets as the service reads them.** Key vault secrets are mounted as files under `/mnt/secrets/<vault>`, as for the java chart. Read them with `spring.config.import=optional:configtree:/mnt/secrets/<vault>/`, or set the variables from the files in the build.

## Using it

`Chart.yaml`:

```yaml
dependencies:
  - name: cftlib
    version: 0.1.0
    repository: 'oci://hmctsprod.azurecr.io/helm'
    condition: cftlib.enabled
```

`values.preview.template.yaml`, with `java.enabled: false` for the preview that runs the pod:

```yaml
cftlib:
  enabled: true
  image: ${IMAGE_NAME}
  ingressHost: ${SERVICE_FQDN}
  applicationPort: 4550
  serviceAccountName: my-team
  vault: my-team
  features: [wa, hmc, localServices]
  env:
    LAUNCHDARKLY_ENV: ${SERVICE_NAME}
  keyVaults:
    my-team:
      secrets:
        - name: gov-notify-key
          alias: NOTIFY_API_KEY
  stubbed:
    - SEND_LETTER_URL
    - name: PAYMENT_API_URL
      path: /payments
  wiremock:
    enabled: true
    volumes:
      - name: wiremock-mocks
        configMap:
          name: ${SERVICE_NAME}-wiremock-stubs
    volumeMounts:
      - name: wiremock-mocks
        mountPath: /home/wiremock/mappings
global:
  tenantId: <tenant id>
  environment: aat
```

### Stubbing dependencies with wiremock

A subchart cannot read the consumer's files, so the stub mappings ConfigMap is the consumer's: a template in the consumer chart that builds a ConfigMap named `<release>-wiremock-stubs` from its own `wiremock-mappings/**/*.json` with `.Files.Glob`, one key per mapping file. The consumer mounts it through `cftlib.wiremock.volumes` and `volumeMounts` as above, with the ConfigMap name written out, as the wiremock chart does not template it. Each name in `stubbed` is set in the cftlib container to the URL of the wiremock service, `http://<release>-wiremock`, plus the entry's `path`. The service name comes from `wiremock.releaseNameOverride`, which defaults to `<release>-wiremock`.

### Authentication and secrets

With `authMode: aat` (the default) the pod uses AAT IDAM and S2S and no simulator:

- The `aat-env` secret of the team vault is mounted at `build/cftlib/.aat-env-<aatEnv.version>`, where cftlib looks for it before calling `az`. Keep `aatEnv.version` equal to the version pinned in `CftlibExec.fetchAndSetAATSecrets` for the rse-cft-lib release in use: it names the file cftlib reads. The vault's latest version of the secret is mounted, unless `aatEnv.vaultVersion` names one. Variables in that file take precedence over the chart's `env`.
- `S2S_URL` and `IDAM_API_URL` are set from `global.environment`. cftlib defaults the token issuers AAT deploys itself (HMC's `OIDC_ISSUER*`, WA's `IDAM_SECURITY_ALLOWED_ISSUER_0` and `_1`); `aat.issuers` replaces any of them.
- The key vault volumes use workload identity. The client id is `workloadIdentityClientId`, or the `azure.workload.identity/client-id` annotation of the service account, looked up on the cluster. If neither gives one the install fails naming both. Under `helm template`, `helm lint` and dry runs nothing can be looked up, so a placeholder id is rendered instead.
- `platformKeyVaults` reads the S2S secrets of the in-JVM services, the system users and IDAM client secrets of work allocation and hearings, from the team vault into environment variables. If `aat-env` already carries any of them, remove the entry: `platformKeyVaults.wa.disabled: true`, or replace its `secrets` list.

### Secrets in the team vault

The pod reads every secret from the team's own vault, so no other team has to grant it access. Copy these into it, under the same names; `bin/copy-secrets.sh <team-vault>` does it without printing a value, and needs read access to the source vaults and write access to yours:

| Secret | From | Needed for |
|---|---|---|
| `aat-env`, at the version `aatEnv.version` names | `rse-cft-lib` | always, with `authMode: aat` |
| `s2s-secret-case-event-handler`, `s2s-secret-workflow-api`, `s2s-secret-task-monitor`, `s2s-secret-task-management-api` | `wa-aat` | `wa` |
| `wa-system-username`, `wa-system-password`, `wa-idam-client-secret` | `wa-aat` | `wa` |
| `hmc-cft-hearing-service-s2s-secret`, `hmc-hmi-inbound-adapter-s2s-secret` | `hmc-aat` | `hmc` |
| `idam-hmc-system-user-username`, `idam-hmc-system-user-password`, `idam-hmc-hmi-inbound-adapter-client-secret` | `hmc-aat` | `hmc` |

The copies do not follow the originals: copy them again when an owner rotates one, and copy `aat-env` again when a new rse-cft-lib release changes the pinned version.

### Images

The SQL Server and Service Bus emulator images come from MCR (`mcr.microsoft.com`). A cluster that cannot pull from MCR needs them imported into `hmctsprod.azurecr.io/imported`, and `serviceBus.sql.image` and `serviceBus.emulator.image` set to match. SQL Server is amd64 only, so the pod needs an amd64 node. Its SA password is generated into the Secret `<release>-servicebus-sql` and kept across upgrades.

## Values

| Value | Default | |
| --- | --- | --- |
| `image` | | Consumer's cftlib image. Required |
| `imagePullPolicy` | `IfNotPresent` | Use a commit-pinned tag |
| `ingressHost` | | Host of the preview, templated. Required |
| `ingressClass`, `ingressAnnotations` | `traefik`, `{}` | |
| `applicationPort` | `8080` | Port of the service, served on `ingressHost` and probed for liveness |
| `serviceAccountName` | namespace name | Service account with workload identity |
| `workloadIdentityClientId` | | Skips looking the client id up on the service account |
| `command`, `args`, `workingDir` | `./gradlew --offline --no-daemon --console=plain bootWithCCD`, `[]`, `/app` | |
| `features` | `[]` | `RSE_LIB_FEATURES`: `camunda`, `servicebus`, `localServices`, `wa`, `hmc` |
| `authMode` | `aat` | `aat` or `local`, set as `RSE_LIB_AUTH_MODE` |
| `maxHeap`, `maxHeapEnv` | `8g`, `CFTLIB_MAX_HEAP` | |
| `readyFile`, `readyFileEnv` | `/tmp/cftlib-configured`, `CFTLIB_READY_FILE` | Marker file for the startup and readiness probes |
| `startupProbe`, `readinessProbe`, `livenessProbe` | 100 x 10s, 15s, TCP 30s x 6 | The startup window is 1000s, inside the CNP library's 1220s helm wait. `livenessProbe.enabled: false` removes it |
| `resources` | 12Gi / 14Gi, 2 / 7 CPU | Requests and limits of the cftlib container |
| `securityContext`, `podSecurityContext` | user 1000, fsGroup 1000 | |
| `nodeSelector`, `tolerations` | `{}`, `[]` | |
| `terminationGracePeriodSeconds` | `30` | |
| `postgresDataPath` | `/app/build/cftlib/postgres` | Mounted on an emptyDir |
| `env` | `{}` | Team's own variables, templated. They replace a variable of the chart with the same name, secret-backed ones included |
| `secretEnv` | `{}` | Variables read from Kubernetes secrets already in the namespace, as `NAME: {secret: <secret>, key: <key>}`. They replace `env` and the chart's own variables of the same name |
| `keyVaults` | `{}` | As the java chart: vault, `excludeEnvironmentSuffix`, `mountPath`, `disabled`, `secrets` (names or name and alias), mounted under `/mnt/secrets/<vault>` |
| `stubbed`, `stubbedUrl` | `[]`, wiremock service | Variables pointed at wiremock. The render fails if `stubbed` is set with neither `wiremock.enabled` nor `stubbedUrl` |
| `wiremock` | `enabled: false` | Values of the `wiremock` subchart. `releaseNameOverride` defaults to `<release>-wiremock` |
| `vault` | `""` | The team's own key vault (without the environment suffix), holding the secrets in [Secrets in the team vault](#secrets-in-the-team-vault). Required with `authMode: aat` |
| `aatEnv.*` | team vault, `aat-env`, `9965bd45e4b9480fbcef609a8a0151f3`, latest, `/app/build/cftlib` | Vault, secret, file version, vault version and directory of the AAT env file. `enabled: false` leaves it to the image |
| `aat.*` | | `s2sUrl`, `idamApiUrl`, `issuers`, `waIdamClientId`, `hmcIdamClientId` |
| `platformKeyVaults` | `wa`, `hmc`, in the team vault | Secrets exposed as environment variables for a feature, and the vault to read them from if not the team vault |
| `serviceBus.enabled` | `""` | Follows `hmc` and `servicebus` in `features`, or force with a boolean |
| `serviceBus.configPath` | `/app/build/cftlib/servicebus/Config.json` | Path in the image of the emulator's Config.json |
| `serviceBus.sql.*`, `serviceBus.emulator.*`, `serviceBus.init.*` | | `image`, `memoryLimitMb`, `sqlWaitInterval`, `securityContext`, `resources` |
| `publicHosts` | xui, CCD, AM, WA | List of `prefix` and `port`, with an optional `feature`. Each is `<prefix><ingressHost>` |
| `global.environment`, `global.tenantId` | `aat`, | Vault suffix, AAT URLs and tenant |
| `global.enableKeyVaults`, `global.disableTraefikTls` | `true`, `false` | |

## Validation

```sh
helm dependency build cftlib
helm lint cftlib -f ci-values.yaml
helm lint cftlib -f ci-values-minimal.yaml
```

`ci-values.yaml` is installed by the pipeline with a stand-in image, in local auth mode and without key vaults. `ci-values-minimal.yaml` feeds kubeconform.
