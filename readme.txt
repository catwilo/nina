nina — identidad, inventario y acceso SSH de los nodos.
Sin argumentos registra este nodo y coordina las claves. nya ejecuta comandos remotos.

CONFIGURACIÓN
  nina                                  Configuración completa: registro y claves entre nodos
  nina self-register                    Solo actualiza registro, alias e IP; no toca claves
  nina ssh-setup [alias]                Sin alias: todos los pares; con alias: solo ese par
  nina github-key [--check|--add]       Comprueba o autoriza la clave local en GitHub

GESTIÓN
  nina devices --help                   Altas, cambios, suspensión y huellas SSH
  nina distribute                       Reintenta enviar el registro a los pares activos

USO DIARIO
  nina status                            Este nodo y los pares activos
  nina status --with-id                  Incluye el ID local para otros programas
  nina devices all                       Incluye nodos suspendidos

Confirma las huellas SSH por un canal independiente antes de aceptarlas.
