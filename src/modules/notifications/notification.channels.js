class BaseChannel {
  get name() { throw new Error("name doit être implémenté"); }
  async send(notification, member) { throw new Error("send() doit être implémenté"); }
}

class InAppChannel extends BaseChannel {
  get name() { return "IN_APP"; }
  async send() { return { status: "DELIVERED" }; }
}

class EmailChannel extends BaseChannel {
  get name() { return "EMAIL"; }
  async send() {
    console.info("[EMAIL] Simulation uniquement; aucun message envoyé.");
    return { status: "SIMULATED" };
  }
}

class SmsChannel extends BaseChannel {
  get name() { return "SMS"; }
  async send() {
    console.info("[SMS] Simulation uniquement; aucun message envoyé.");
    return { status: "SIMULATED" };
  }
}

class WhatsAppChannel extends BaseChannel {
  get name() { return "WHATSAPP"; }
  async send() {
    console.info("[WHATSAPP] Simulation uniquement; aucun message envoyé.");
    return { status: "SIMULATED" };
  }
}

export const ChannelRegistry = {
  IN_APP: new InAppChannel(),
  EMAIL: new EmailChannel(),
  SMS: new SmsChannel(),
  WHATSAPP: new WhatsAppChannel(),
};