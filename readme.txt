nina — identidad, inventario y acceso SSH de los nodos.
Sin argumentos registra este nodo y coordina las claves. nya ejecuta comandos remotos.

IDENTIDAD
  nina identity alias <id>              Alias de un ID registrado
  nina identity letter                  Miko crea IDs nuevos: C → C17
  nina identity prefix                  Miko migra N0123456789abcdef17 → C17

CONFIGURACIÓN
  nina                                  Configuración completa: registro y claves entre nodos
  nina self-register                    Solo actualiza registro, alias e IP; no toca claves
  nina bootstrap-keys                   Solo repara claves SSH entre todos los pares
  nina ssh-setup <alias>                Repara el acceso SSH de un par concreto
  nina github-key [--check|--add]       Comprueba o autoriza la clave local en GitHub

GESTIÓN
  nina devices --help                   Altas, cambios, suspensión y huellas SSH
  nina identity letter set [alias] A-Z  Cambia una letra de Miko si está libre
  nina distribute                       Reintenta enviar el registro a los pares activos

USO DIARIO
  nina status                            Este nodo y los pares activos
  nina status --with-id                  Incluye el ID local para otros programas
  nina devices all                       Incluye nodos suspendidos

Confirma las huellas SSH por un canal independiente antes de aceptarlas.
