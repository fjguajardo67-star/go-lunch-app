# Go Lunch — comedor CICSA · Glovis

Sistema de pedidos y entrega para el comedor de Glovis. **Se opera como web app**:
el empleado pide desde el navegador con su número de empleado, y el repartidor
confirma la entrega escaneando el QR de la etiqueta.

Vive en **https://glovis.cicsacomedores.com.mx** (Railway; push a `main` = deploy).

## CICSA Mensajería · pruebas locales
En Meta Developers, app 1195980649435089, Paso 1 Probar, verificar el destinatario y generar
un identificador temporal con acceso a la cuenta de prueba. Ejecutar en la computadora de confianza
`CICSA_PRUEBA_DESTINO=52XXXXXXXXXX node tools/mensajeria.mjs` con el número autorizado por Meta.
Abrir http://127.0.0.1:4178 y pegar el identificador únicamente en el formulario local.
Comprobar la conexión y luego enviar el saludo una vez. Confirmar la recepción en el teléfono.
Cada envío y creación tiene un solo intento por ejecución. Ante un error comprobar el resultado en Meta antes de reiniciar.
Detener con Ctrl+C. No guardar el identificador en el repositorio ni grabarlo en video.

Para revisión, grabar el envío y la recepción. Por separado, grabar la creación de la plantilla
de cobertura con datos ficticios en la cuenta de pruebas si Meta concede ese permiso.
La consola no activa el bot de pedidos, la línea corporativa ni la mensajería masiva.
La coexistencia requiere comprobar elegibilidad y completar el registro específico de WhatsApp Business.

## Coexistencia · receptor independiente de estados

La configuración de registro insertado de Meta «Go Lunch CICSA Coexistencia»
(2283814029011703) corresponde a CICSA Mensajería (1195980649435089).
Es un identificador de configuración, no una credencial. El receptor no requiere
un permiso de envío ni un identificador de acceso permanente para funcionar.

- Por defecto la ruta permanece apagada. Para pruebas aisladas, ejecutar
  `node --test test/cicsa-estados.test.mjs test/cicsa-mensajeria.test.mjs`.
  Se usan solicitudes locales, firmas ficticias y almacenamiento simulado.
- Antes de activar en otro entorno, comprobar la cuenta y la línea en Meta,
  revisar el tratamiento de datos con los proveedores y desactivar el registro
  de cuerpos, firmas y parámetros de consulta en servidores y proxies.
- Configurar en el servidor `CICSA_APP_SECRET` (secreto de CICSA Mensajería),
  `CICSA_VERIFY_TOKEN` (valor aleatorio independiente de al menos 16 caracteres),
  `CICSA_WABA_ID` y `CICSA_PHONE_ID` (identificadores de cuenta y línea, no el teléfono).
  Mantener `WHATSAPP_ENABLED` apagado. La activación simultánea del bot y el
  receptor o la falta de parámetros con el receptor activo impiden el arranque.
- Solo tras autorización de despliegue, habilitar `CICSA_ESTADOS_ENABLED=on`
  y usar la ruta HTTPS `/webhook/cicsa-estados` para el desafío y las notificaciones.
  Para desactivar, retirar la suscripción correspondiente y apagar esta variable.
- El receptor valida la firma sobre los bytes originales. De los eventos messages
  solo aplica sent, failed, delivered y read a registros de envios con message_id
  coincidente. No crea envíos. Los eventos sin registro se descartan. Un error de
  almacenamiento devuelve 503 para permitir reintentos. No persiste conversaciones.
- El alta de la línea es un paso separado. Usar solo incorporación de la aplicación
  WhatsApp Business, sin importar historial ni contactos. Detenerse si se solicita
  migración, eliminación o registro convencional. Coordinar la revinculación de equipos
  secundarios. No apuntar al bot /webhook. Este receptor no gestiona el alta ni la
  sincronización de conversaciones.

## Las páginas

| Página | Para quién |
|---|---|
| `/pedido.html` | El empleado — es la que abre el QR del cartel. La raíz redirige aquí |
| `/cobertura.html` | El supervisor autorizado — solicita coberturas del segundo turno |
| `/admin.html` | El encargado — empleados, menús, pedidos, reportes, comanda |
| `/entrega.html` | El repartidor — escanea y confirma entregas (instalable como app) |
| `/qr.html` | El QR de `pedido.html` para imprimir y pegar |
| `/manual.html` | Manual de operación |
| `/instalar-entrega.html` | Cómo instalar la app de entrega en el teléfono |

## Cómo funciona

**Pedir.** El empleado entra a `/pedido.html`, se identifica con su **número de
empleado** (no con su teléfono) y elige del menú de mañana. Puede cambiarlo las
veces que quiera hasta el **corte de las 20:00 hrs**.

**Cocinar.** A las **20:05** un cron genera la comanda del día siguiente. También
se pueden sacar a mano desde el panel:

- `/comanda/:fecha` — el conteo por platillo para la cocina
- `/etiquetas/:fecha` — una etiqueta por pedido, con QR

**Entregar.** Cada etiqueta lleva un QR que codifica `numero_empleado|fecha`. El
repartidor lo escanea desde `/entrega.html` y la app confirma contra el pedido de
ese día. Las entregas se mandan **en lote**, así que el escáner sigue funcionando
sin señal y sincroniza cuando vuelve.

Si la entrega pasa de la hora del turno más 15 minutos, cuenta como **tardía** y
pide un motivo del catálogo (`acceso_puerto`, `trafico`, `cliente_ausente`,
`cocina`…). Un motivo inventado no se guarda: solo los del catálogo.

Desde el **7 de noviembre de 2026**, las únicas zonas son:

| Zona | Ubicación | Turno A | Turno B |
|---|---|---|---|
| ASLA (LZCA) | Fuera del puerto | 10:00 | 18:00 |
| REFIS (LZCR) | Dentro del puerto | 10:00 | 17:30 (desde 20/nov/2026) |

La regla compartida vive en `public/operacion.js`. Se conservan las claves
internas `zona_vdc` (ASLA) y `zona_refris` (REFIS) para mantener historial,
permisos y escaneos pendientes sin migrar datos. No existe una tercera zona.
Las entregas anteriores al 7 de noviembre conservan su horario de 17:00
para el turno B. REFIS conserva las 17:00 hasta el 19 de noviembre; desde el
20 de noviembre pasa a las 17:30. No se recalifica el historial.

**Cobertura del segundo turno.** Un supervisor autorizado entra con número de
empleado y clave personal, y antes de las **14:45** arma una solicitud consolidada
para personal que extenderá su jornada. Selecciona una de tres opciones rápidas
por empleado, zona y responsable. Cocina produce hasta las 16:30 y entrega a las
17:30 en REFIS y a las 18:00 en ASLA. Los folios con una hora de entrega
explícita conservan esa programación. Las etiquetas usan `EX|uuid|fecha`, por lo que no chocan con un pedido
regular del mismo empleado. El repartidor escanea cada recipiente y confirma una
sola vez quién recibe el folio; si cambia el receptor, escanea su gafete Glovis.

## Base de datos

La carga de empleados requiere únicamente nombre y número de empleado. El
teléfono es opcional. Para conservar los vínculos existentes sin migrar datos,
la columna histórica `empleados.telefono` admite también una clave interna
`emp_<número de empleado codificado en hexadecimal UTF-8>`. Esa clave no es un
teléfono: la interfaz muestra «Sin teléfono» y WhatsApp no intenta enviársela.
Los cruces de pedidos y accesos usan `claveEmpleado` para mantener identidades
distintas. Las altas se resuelven por `numero_empleado`: una recarga actualiza
nombre/estado y conserva clave, historial y asignaciones omitidas. El teléfono
existente solo cambia mediante la acción dedicada Agregar/Editar teléfono.

Postgres en Supabase, proyecto **`glovis-cicsa-app`**
(`fihjgndxgcbstqnyrygv`). Tablas propias:

```
empleados   menus   pedidos   envios
supervisores_cobertura   menus_cobertura
solicitudes_cobertura    solicitudes_cobertura_items
```

⚠ **El proyecto es COMPARTIDO con Grill Express**, que vive en las mismas bases con
sus propias tablas (`platillos`, `pedidos_grill`, `clientes`, `cupos_grill`,
`reservas_grill`). Por eso la tabla de pedidos de allá se llama `pedidos_grill`:
el nombre `pedidos` ya era de aquí. **No tocar sus tablas.**

El SQL vive en `schema.sql` y se pega a mano en el SQL Editor de Supabase.

## Endpoints

Las rutas administrativas exigen `x-admin-key`. Reparto y cobertura usan sesiones
personales firmadas y con scopes separados.

| Método | Ruta | Qué hace |
|---|---|---|
| GET | `/health` | Estado del servicio |
| GET | `/comanda/:fecha` | Comanda de cocina (HTML para imprimir) |
| GET | `/etiquetas/:fecha` | Etiquetas con QR (HTML para imprimir) |

**Pedido — público, sin clave.** Es lo que usa el empleado:

| Método | Ruta | Qué hace |
|---|---|---|
| POST | `/pedido/identificar` | Valida el número de empleado |
| GET | `/pedido/estado` | Menú de mañana y pedido actual |
| POST | `/pedido` | Registra o cambia el pedido |
| POST | `/pedido/rating` | Calificación de la comida |

**Entrega — clave propia.** Acepta `ENTREGA_KEY` **o** `ADMIN_KEY`. Van separadas
para poder rotar la del repartidor —si pierde el teléfono o cambia la persona— sin
tocar la de administración:

| Método | Ruta | Qué hace |
|---|---|---|
| GET | `/api/entrega/:fecha` | Pedidos del día para el escáner |
| POST | `/api/entrega` | Confirma entregas **en lote** |

**Cobertura — sesión propia del supervisor:**

| Método | Ruta | Qué hace |
|---|---|---|
| POST | `/cobertura/login` | Inicia sesión con número y clave personal |
| GET | `/cobertura/estado` | Menú, horario y solicitud de hoy |
| GET | `/cobertura/empleado/:numero` | Confirma un empleado de la plantilla |
| POST/DELETE | `/cobertura/solicitud` | Guarda, modifica o cancela antes del corte |
| GET | `/comanda-cobertura/:fecha` | Comanda especial imprimible |
| GET | `/etiquetas-cobertura/:fecha` | Etiquetas especiales imprimibles |

**Administración — `x-admin-key`:**

| Método | Ruta | Qué hace |
|---|---|---|
| GET/POST | `/api/empleados` | Lista / crea / actualiza |
| PUT | `/api/empleados/:telefono/activo` | Activa o desactiva |
| PUT | `/api/empleados/:telefono/telefono` | Corrige el teléfono |
| DELETE | `/api/empleados/:telefono` | Elimina |
| GET/POST | `/api/menu`, `/api/menu/:fecha` | Consulta y publica menú |
| GET | `/api/menus-proximos` | Menús ya publicados |
| GET | `/api/pedidos/:fecha` · `/api/pedidos?ini=&fin=` | Pedidos por día o rango |
| GET | `/api/resumen-cocina/:fecha` | Conteo por platillo |
| GET | `/api/reportes` · `/api/dashboard/:fecha` | Reportes y tablero |
| POST | `/api/enviar-menu` | Envío masivo por WhatsApp (inactivo hasta Meta) |
| GET/POST | `/api/cobertura/supervisores` | Consulta y autoriza supervisores |
| PUT/POST | `/api/cobertura/supervisores/:id` · `/:id/clave` | Estado, vigencia y clave |
| GET/POST | `/api/cobertura/menu/:fecha` · `/api/cobertura/menu` | Menú especial del día |
| GET | `/api/cobertura/solicitudes/:fecha` | Solicitudes y conteo de cobertura |

## Variables de entorno

En Railway. Las de WhatsApp pueden ir vacías durante las pruebas locales: la web app
no las necesita.

| Variable | Para qué |
|---|---|
| `SUPABASE_URL`, `SUPABASE_KEY` | Base de datos (key `service_role`) |
| `ADMIN_KEY` | Panel y rutas `/api/*` |
| `ENTREGA_KEY` | Solo el escáner del repartidor |
| `ENTREGA_SESSION_SECRET` | Firma sesiones personales de reparto |
| `SUPERVISOR_SESSION_SECRET` | Firma sesiones de cobertura; puede heredar temporalmente la de reparto |
| `TZ` | `America/Mexico_City` (default si no se pone) |
| `CRON_COCINA` | Comanda automática de las 20:05 |
| `TELEFONO_COCINA` | A dónde llega la comanda |
| `PORT` | Lo pone Railway |
| `WHATSAPP_TOKEN`, `WHATSAPP_PHONE_ID`, `WHATSAPP_API_VERSION` | WhatsApp — inactivas |
| `VERIFY_TOKEN`, `APP_SECRET` | Webhook de Meta — inactivas |

## Parámetros de operación

- **Corte de pedidos:** 20:00 hrs — se pide para el día siguiente
- **Comanda automática:** 20:05 hrs
- **Turnos de entrega:** A 10:00 en ambos patios · B 17:30 REFIS (desde 20/nov/2026; antes 17:00) / 18:00 ASLA, con 15 min de tolerancia interna
- **Cobertura:** solicitud hasta 14:45 · alarma e impresión de comanda al cierre · salida 16:30 · entrega por zona según turno B
- **Zona horaria:** `America/Mexico_City` (Lázaro Cárdenas, Michoacán)
- **Escala actual:** ~125 empleados

## Correr en local

```bash
npm install
cp .env.example .env    # llena SUPABASE_URL, SUPABASE_KEY y ADMIN_KEY
npm start               # http://localhost:3000
```

Sin `.env` el servidor arranca pero cualquier ruta que toque la base falla.

## Cómo se trabaja este repo

**Push a `main` = deploy inmediato a Railway.** Nunca commitear directo a `main`:
rama → PR → merge → verificar en `/health`.

El agente **sí crea y mergea PRs**, pero **solo cuando el dueño lo pide** — nunca
por iniciativa propia. La condición viene del incidente del 23/ago/2026 en
`~/grill-express` (ver su `HANDOFF.md` §3.0): al mergear se desplegó trabajo que
el dueño no había decidido soltar. El punto no es quién puede mergear, es que el
dueño decida **qué sale y cuándo**.

Antes de mergear: revisar qué lleva la rama de verdad y ensayar el merge. Después:
comprobar que `/health` responda desde el dominio, no dar el deploy por hecho.

El SQL nuevo va a `schema.sql` y lo pega el dueño en Supabase. Y como el proyecto
es compartido, jamás tocar las tablas de Grill Express.

## Edición de menús

El usuario interno `diana` requiere una contraseña exclusiva en DIANA_MENU_KEY.
Permite publicar y editar los dos menús y consultar Dashboard y reportes.
Elimina esa variable y redespliega para revocar el acceso. El perfil y la
clave de reparto se administran por separado.

## Acceso del gerente

Configurar `GERENTE_KEY` en Railway con una contraseña propia, distinta de
`ADMIN_KEY` y de las claves de reparto. En el panel se ingresa con el usuario
`gerente` y esa contraseña. No se crean tablas ni se cambian las claves existentes.
La contraseña del gerente permite el resto de la administración, consulta e
impresión, pero el servidor devuelve 403 en cualquier escritura sobre
`/api/empleados`, `/api/menu` y `/api/cobertura/menu`, incluidas sus subrutas.
El administrador mantiene todos sus permisos. Si no se configura `GERENTE_KEY`,
el acceso de gerente permanece deshabilitado.

## Acceso de solo lectura para monitoreo

Configurar `MONITOREO_KEY` en Railway con una contraseña aleatoria propia y distinta
de las claves de administración, gerente y reparto. El usuario es `monitoreo`.
Sin esa variable el acceso queda deshabilitado. Rotarla revoca la contraseña
anterior sin cambiar las otras cuentas; nunca se guarda en el repositorio.

La vista abre el dashboard de hoy y permite Pedidos, Coberturas, Recorridos y
Reportes/PDF/Excel. Oculta altas, autorizaciones, claves, menús y configuración.
No activa sonido ni impresión automática. El middleware del panel rechaza todas
las escrituras para este rol, incluidas futuras rutas. En `/api/entrega` solo
admite `GET /bitacora` con el usuario `monitoreo`; bloquea descargas de la app de
reparto, GPS y registro de entregas. No requiere migración ni cambia cuentas
existentes. La clave no se devuelve en la respuesta de sesión.

## Impresión programada en Windows

Paquete: `public/impresion-windows.zip`; fuentes en `tools/impresion-windows/`.
Instala Node.js LTS (22+) y SumatraPDF en la PC Windows; extrae el paquete y
abre `Instalar.cmd`. Elige las colas instaladas para Brother QL-800 (62 × 40 mm)
y POS58 (58 mm), introduce la clave de gerente y prueba los dos PDF.
Solo escribir ACTIVAR después de revisar la salida física crea la tarea diaria
GoLunch-Impresion-2130 a las 21:30. Usa el usuario actual, con sesión iniciada,
y la zona de Windows Central Standard Time (Mexico).

No hay credenciales dentro del ZIP. La clave queda cifrada con DPAPI en
%LOCALAPPDATA%\GoLunchImpresion. El registro y los PDF quedan por fecha.
La marca de envío confirma aceptación por la cola, no impresión física.
Un trabajo con estado enviando no se reintenta automáticamente porque pudo
haber salido antes de un fallo. Revisar la cola antes de usar Reimprimir.cmd.
La tarea solo imprime el servicio regular de mañana y omite fechas sin pedidos.
Las coberturas conservan su flujo independiente.

La comanda térmica se obtiene con `?ancho=58`; el generador Windows calcula el
largo del ticket. Las etiquetas conservan sus QR y páginas de 62 × 40 mm.
Para reconstruir el ZIP: `python3 tools/empaquetar-impresion.py`.
La ejecución de PowerShell, registro de la tarea y salida en hardware requieren
validación en Windows; las pruebas de repositorio no simulan esos controladores.

## Vigencia del menú especial

Coberturas publica las tres opciones por un periodo inclusivo (`fecha_inicio`,
`fecha_final`, máximo 366 días). `publicar_menu_cobertura_periodo` materializa
cada fecha en `menus_cobertura` conservando las referencias de solicitudes.
Las columnas `vigencia_desde`, `vigencia_hasta` y `periodo_id` permiten volver
a cargar y editar la publicación completa. Los menús anteriores sin periodo
siguen funcionando como publicaciones de un día.

La RPC es atómica, comparte los cerrojos diarios de `guardar_solicitud_cobertura`
y solo puede ejecutarla `service_role`. Rechaza solapamientos entre periodos y
cambios o retiros de fechas con solicitudes confirmadas. Acortar un periodo
inactiva sus fechas excluidas sin borrar historial. El supervisor sigue
consultando solo el menú de su día y las coberturas conservan el corte 14:45.

Migración: `supabase/migrations/20261107014010_menu_cobertura_vigencia.sql`.
La migración aditiva se aplica antes del código; no publica ni modifica el
contenido de menús existentes. La cuenta gerente conserva menús en solo lectura.

## Acceso provisional PROV01

PROV01 solicita nombre completo y usa las mismas reglas de fecha, zona, turno,
menú y corte del pedido regular. La leyenda fija «Autorizado por el supervisor
10129» representa una autorización general, no una aprobación individual ni una
entrega. No existen PROV02 ni números ficticios 1111/2222.

Cada sesión provisional firmada conserva un nombre inmutable y una referencia
aleatoria PROV01-<32 hex>. Al confirmar, se guarda una identidad interna inactiva
con clave emp_<hex>, compatible con las relaciones y el QR existentes. No aparece
en plantilla ni permite acceso regular. La administración no puede renombrar,
activar ni eliminar estas identidades desde las rutas de empleados. El nombre y
la leyenda se muestran en pedidos e impresos; la referencia solo identifica el
QR. No requiere migración ni modificar registros existentes.

La firma usa ENTREGA_SESSION_SECRET (o ADMIN_KEY), scope propio y vigencia de siete
días. sessionStorage conserva el token por nombre para reintentos y modificaciones
en la misma pestaña. Otra sesión puede representar otra persona, incluso homónima:
no se deduplica por nombre. Revisar con administración antes de repetir un pedido
ya hecho desde otro dispositivo. El alta interna es idempotente y un fallo al
guardar comida no activa al empleado ni cuenta una comida.

### Comprobación de nuevo ingreso (solo pedido regular)

PROV01 requiere nombres y apellido paterno; el materno es opcional. El servidor
firma esos componentes, consulta el catálogo completo al identificar y lo vuelve
a consultar antes de guardar. Un empleado incorporado durante la sesión tampoco
puede confirmar con el token anterior. Una coincidencia devuelve 409 sin revelar
el nombre o número del registro encontrado; un fallo de consulta impide continuar.
Se incluyen registros inactivos y se excluyen identidades internas PROV01.

La clave de comparación es primer nombre + apellido paterno, sin distinción de
caja, espacios o acentos (Ñ se mantiene). El segundo nombre y el apellido materno
no participan. Para «Apellidos, Nombres», la coma determina el orden. Hay registros
históricos sin coma en ambos órdenes: se consideran ambas interpretaciones y una
coincidencia posible requiere usar el número real o consultar al supervisor. Los
apellidos con partículas (de la, de los, del, San, Santa) se comparan completos.
No se corrige ni reordena el catálogo automáticamente. La regla puede bloquear
homónimos y no verifica la identidad de quien captura un nombre distinto. Las
rutas de coberturas conservan sus reglas actuales.

También se comprueba el intercambio de Nombre(s) y Apellido paterno antes de
permitir identificar o guardar un pedido PROV01. Se compara el primer nombre
del campo Paterno con el primer grupo de apellido de Nombre(s), conservando
partículas. Una coincidencia devuelve 409 / revisar_datos_provisional con
«Revisa tus datos y vuelve a intentar», sin reordenar ni persistir la entrada.
Admite nombres múltiples y ambos apellidos intercambiados; no compara por
subcadenas ni por apellido materno. No afecta a accesos normales ni coberturas.
